import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:speech_to_text/speech_to_text.dart' as stt;
import 'package:google_mlkit_translation/google_mlkit_translation.dart';

import '../models/history_item.dart';
import '../services/history_repository.dart';
import 'history_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final stt.SpeechToText _speech = stt.SpeechToText();
  bool _speechEnabled = false;
  bool _isListening = false;
  String _lastWords = '';
  String _status = '';
  List<stt.LocaleName> _locales = [];
  String? _selectedLocaleId;
  bool _retryingWithFallback = false;
  // Guard flags for controlled auto-resume on transient errors
  bool _userInitiatedStop = false; // set true only while user triggers stop
  bool _resumingAfterError = false; // throttle auto-resume to avoid loops
  String _sessionBase = ''; // preserves prior transcript across sessions

  // Translation state
  bool _translateEnabled = false;
  String _translateFromCode = 'en';
  String? _translatedText;
  OnDeviceTranslator? _translator;
  final OnDeviceTranslatorModelManager _modelManager = OnDeviceTranslatorModelManager();

  // History
  final _historyRepo = HistoryRepository();
  NoteCategory _lastChosenCategory = NoteCategory.ideas;

  // Voice command de-bounce tag
  String _lastCmdTag = '';

  @override
  void initState() {
    super.initState();
    _initSpeech();
  }

  @override
  void dispose() {
    _translator?.close();
    super.dispose();
  }

  Future<void> _initSpeech() async {
    final available = await _speech.initialize(
      onStatus: (s) async {
        if (!mounted) return;
        final ended = s.contains('notListening') || s == 'done';
        if (ended && !_userInitiatedStop) {
          // Seamless manual-mode: resume quietly and keep UI in listening state
          if (!_resumingAfterError) {
            _resumingAfterError = true;
            await Future.delayed(const Duration(milliseconds: 120));
            if (mounted && !_userInitiatedStop) {
              _startListening(forceLocaleId: _selectedLocaleId);
            }
            await Future.delayed(const Duration(milliseconds: 120));
            _resumingAfterError = false;
          }
          if (mounted) {
            setState(() {
              // keep displaying Listening… via _isListening=true
              _isListening = true;
            });
          }
          return;
        }
        setState(() {
          _status = s;
          if (ended && _userInitiatedStop) {
            _isListening = false;
          }
        });
      },
      onError: (e) {
        final msg = e.errorMsg;
        final lower = msg.toLowerCase();
        // Treat these as transient and resume if not a user stop. Do not change transcript or show error.
        if (lower.contains('error_no_match') || lower.contains('error_speech_timeout')) {
          if (mounted) setState(() {}); // keep existing status
          if (!_userInitiatedStop && !_resumingAfterError) {
            _resumingAfterError = true;
            // Small delay to let the platform settle before resuming
            Future.delayed(const Duration(milliseconds: 120), () {
              if (!mounted) return;
              // Only resume if the user hasn't stopped in the meantime
              if (!_userInitiatedStop) {
                _startListening(forceLocaleId: _selectedLocaleId);
              }
              // Release after an extra beat to absorb onStatus transitions
              Future.delayed(const Duration(milliseconds: 120), () {
                _resumingAfterError = false;
              });
            });
          }
          return;
        }
        if ((lower.contains('error_language_not_supported') || lower.contains('error_language_unavailable')) && !_retryingWithFallback) {
          // Try to find a supported variant for the same base language
          final base = _baseLangFromLocaleId(_selectedLocaleId);
          final variant = base == null ? null : _findSupportedVariantForBase(base);
          final fallback = variant ?? _pickBestLocaleId(_locales, null);
          if (fallback != null && fallback != _selectedLocaleId) {
            _retryingWithFallback = true;
            _startListening(forceLocaleId: fallback).whenComplete(() {
              _retryingWithFallback = false;
            });
            setState(() {
              _status = "Info: language unavailable, fell back to $fallback";
              _selectedLocaleId = fallback;
            });
            return;
          }
          // As a final fallback, try system default by not forcing a locale
          _retryingWithFallback = true;
          _startListening(forceLocaleId: null).whenComplete(() {
            _retryingWithFallback = false;
          });
          setState(() {
            _status = 'Info: language unavailable, using system default';
          });
          return;
        }
        setState(() => _status = "Error: '${e.errorMsg}'");
      },
      debugLogging: true,
    );
    final locales = await _speech.locales();
    final systemLocale = await _speech.systemLocale();
    setState(() {
      _speechEnabled = available;
      _locales = locales;
      _selectedLocaleId = _pickBestLocaleId(locales, systemLocale?.localeId);
    });
  }

  String? _pickBestLocaleId(List<stt.LocaleName> locales, String? systemId) {
    final ids = locales.map((e) => e.localeId).toList();
    if (systemId != null && ids.contains(systemId)) return systemId;
    const fallbacks = <String>['en_US', 'en-GB', 'en_GB', 'en_US_POSIX'];
    for (final fb in fallbacks) {
      final match = ids.firstWhere(
        (id) => id.toLowerCase() == fb.toLowerCase(),
        orElse: () => '',
      );
      if (match.isNotEmpty) return match;
    }
    return ids.isNotEmpty ? ids.first : null;
  }

  Future<void> _startListening({String? forceLocaleId}) async {
    if (!_speechEnabled || _speech.isListening) return;
    _lastCmdTag = '';
    // Remember what we already have to keep it when a new engine session starts
    _sessionBase = _lastWords.trimRight();
    _userInitiatedStop = false; // clear manual stop guard when beginning a new session
    setState(() {
      _isListening = true;
    });
    final currentId = forceLocaleId ?? _selectedLocaleId;
    final supportedIds = _locales.map((e) => e.localeId).toSet();
    final effectiveId = (currentId != null && supportedIds.contains(currentId))
        ? currentId
        : _pickBestLocaleId(_locales, null);
    try {
      await _speech.listen(
        onResult: (result) {
          final words = result.recognizedWords.trim();
          if (words.isEmpty) return; // don't wipe transcript on empty bursts
          setState(() {
            final needsSpace = _sessionBase.isNotEmpty && !_sessionBase.endsWith(' ');
            _lastWords = _sessionBase.isEmpty
                ? words
                : (_sessionBase + (needsSpace ? ' ' : '') + words);
          });
          // Evaluate commands against the full transcript for reliability
          _handleVoiceCommands(_lastWords);
          if (_translateEnabled) _scheduleTranslate();
        },
        localeId: effectiveId,
        partialResults: true,
        // Keep listening until manually stopped (very long limits)
        // Confirmation mode gives better manual control.
        listenMode: stt.ListenMode.confirmation,
        listenFor: const Duration(hours: 1),
        // Large pause window to avoid unintended auto-stop on short silences
        pauseFor: const Duration(minutes: 5),
        cancelOnError: false,
      );
      if (_translateEnabled) {
        _scheduleTranslate();
      } else {
        setState(() => _translatedText = null);
      }
      if (effectiveId != currentId) {
        setState(() {
          _selectedLocaleId = effectiveId;
          _status = "Info: locale not supported, fell back to $effectiveId";
        });
      }
    } catch (e) {
      setState(() {
        _status = "Error starting listen: $e";
        _isListening = false;
      });
    }
  }

  Future<void> _handleVoiceCommands(String text) async {
    final lower = text.toLowerCase();
    String? tag;
    // Save-first priority if both are present
    final base = _baseLangFromLocaleId(_selectedLocaleId) ?? 'en';
    final savePhrases = <String>{
      // English
      'save note','save','save this','save it','store',
      // German
      'speichern','speicher','speichere','speichern sie','speichern sie das','sichern','sichere','sparen',
      // Spanish
      'guardar','salvar',
      // French
      'sauvegarder','enregistrer',
      // Italian / Portuguese
      'salva','salvare','salvar',
    };
    final clearPhrases = <String>{
      // English
      'clear text','clear','delete','erase','remove','reset',
      // German
      'löschen','leeren','reinigen','säubern','zurücksetzen','klar',
      // Spanish
      'borrar','limpiar','vaciar',
      // French
      'effacer','vider','nettoyer',
      // Italian / Portuguese
      'cancella','cancellare','svuota','pulire','apagar','limpar',
    };

    // Bias toward phrases of the current base language by checking them first
    List<String> prioritized(Iterable<String> all, String baseLang) {
      final langBuckets = <String, List<String>>{
        'en': ['save note','save','save this','save it','store','clear text','clear','delete','erase','remove','reset'],
        'de': ['speichern','speichere','speichern sie','löschen','leeren','reinigen','säubern','zurücksetzen','klar','sichern','sichere','sparen'],
        'es': ['guardar','salvar','borrar','limpiar','vaciar'],
        'fr': ['sauvegarder','enregistrer','effacer','vider','nettoyer'],
        'it': ['salva','salvare','cancella','cancellare','svuota','pulire'],
        'pt': ['salvar','guardar','apagar','limpar'],
      };
      final top = langBuckets[baseLang] ?? [];
      final setAll = all.toSet();
      return [
        ...top.where(setAll.contains),
        ...setAll.difference(top.toSet()),
      ];
    }

    // Focus detection on the most recent words to avoid earlier words like
    // "save" blocking a later "clear".
    final tokens = lower.split(RegExp(r'\s+')).where((t) => t.isNotEmpty).toList();
    final tailStart = tokens.length > 4 ? tokens.length - 4 : 0;
    final tail = tokens.sublist(tailStart).join(' ');

    int lastIndexOfAny(String haystack, Iterable<String> phrases) {
      int idx = -1;
      for (final p in phrases) {
        final pos = haystack.lastIndexOf(p);
        if (pos > idx) idx = pos;
      }
      return idx;
    }

    final tailSave = lastIndexOfAny(tail, prioritized(savePhrases, base));
    final tailClear = lastIndexOfAny(tail, prioritized(clearPhrases, base));
    if (tailSave < 0 && tailClear < 0) return;
    if (tailSave > tailClear) {
      tag = 'save-${text.length}';
    } else if (tailClear > tailSave) {
      tag = 'clear-${text.length}';
    } else if (tailClear == tailSave && tailClear >= 0) {
      // If both end at same position, favor 'clear'
      tag = 'clear-${text.length}';
    }
    if (tag == null || tag == _lastCmdTag) return;
    _lastCmdTag = tag;

    if (tag.startsWith('clear')) {
      await _stopListening();
      _clearTranscription();
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Command: cleared text')),
      );
    } else if (tag.startsWith('save')) {
      await _stopListening();
      // Voice command opens category picker. Clean command words from text first.
      final cleaned = _cleanCommandSuffix(_lastWords);
      await _promptSaveWithCategory(overrideText: cleaned);
    }
  }

  String _cleanCommandSuffix(String text) {
    var out = text;
    final patterns = <String>[
      // English
      r'(?:\s+)?(?:save(?:\s+note)?)\s*[\.!?…,:;]*\s*$',
      r'(?:\s+)?(?:clear(?:\s+text)?)\s*[\.!?…,:;]*\s*$',
      // German
      r'(?:\s+)?(?:speichern|speichere|speichern\s+sie|sichern|sichere|sparen)\s*[\.!?…,:;]*\s*$',
      r'(?:\s+)?(?:löschen|leeren|reinigen|säubern|zurücksetzen|klar)\s*[\.!?…,:;]*\s*$',
      // Spanish
      r'(?:\s+)?(?:guardar|salvar)\s*[\.!?…,:;]*\s*$',
      r'(?:\s+)?(?:borrar|limpiar|vaciar)\s*[\.!?…,:;]*\s*$',
      // French
      r'(?:\s+)?(?:sauvegarder|enregistrer)\s*[\.!?…,:;]*\s*$',
      r'(?:\s+)?(?:effacer|vider|nettoyer)\s*[\.!?…,:;]*\s*$',
      // Italian / Portuguese
      r'(?:\s+)?(?:salva|salvare|salvar|guardar)\s*[\.!?…,:;]*\s*$',
      r'(?:\s+)?(?:cancella|cancellare|svuota|pulire|apagar|limpar)\s*[\.!?…,:;]*\s*$',
    ];
    for (final p in patterns) {
      out = out.replaceFirst(RegExp(p, caseSensitive: false), '');
    }
    return out.trimRight();
  }

  void _scheduleTranslate() {
    final text = _lastWords.trim();
    if (text.isEmpty || !_translateEnabled) return;
    _translateLatest(text);
  }

  Future<void> _translateLatest(String text) async {
    final toCode = _baseLangFromLocaleId(_selectedLocaleId);
    final fromCode = _translateFromCode;
    if (toCode == null) return;
    try {
      final fromLang = _toTranslateLanguage(fromCode);
      final toLang = _toTranslateLanguage(toCode);
      final toCodeBcp = toLang.bcpCode;
      final fromCodeBcp = fromLang.bcpCode;
      if (!await _modelManager.isModelDownloaded(toCodeBcp)) {
        await _modelManager.downloadModel(toCodeBcp);
      }
      if (!await _modelManager.isModelDownloaded(fromCodeBcp)) {
        await _modelManager.downloadModel(fromCodeBcp);
      }
      if (_translator == null ||
          _translator!.sourceLanguage != fromLang ||
          _translator!.targetLanguage != toLang) {
        await _translator?.close();
        _translator = OnDeviceTranslator(
          sourceLanguage: fromLang,
          targetLanguage: toLang,
        );
      }
      final translated = await _translator!.translateText(text);
      if (mounted) {
        setState(() => _translatedText = translated);
      }
    } catch (e) {
      if (mounted) {
        setState(() => _status = 'Translate error: $e');
      }
    }
  }

  String? _baseLangFromLocaleId(String? localeId) {
    if (localeId == null || localeId.isEmpty) return null;
    final id = localeId.replaceAll('_', '-');
    final parts = id.split('-');
    return parts.isNotEmpty ? parts.first.toLowerCase() : null;
  }

  String? _findSupportedVariantForBase(String base) {
    // Look for a localeId that starts with the base language (e.g., 'en_US', 'en-GB')
    for (final l in _locales) {
      final id = l.localeId.replaceAll('_', '-').toLowerCase();
      if (id.startsWith('$base-')) return l.localeId;
    }
    // If none found, return null and let caller use generic fallback
    return null;
  }

  TranslateLanguage _toTranslateLanguage(String code) {
    switch (code.toLowerCase()) {
      case 'en':
        return TranslateLanguage.english;
      case 'de':
        return TranslateLanguage.german;
      case 'ja':
        return TranslateLanguage.japanese;
      case 'es':
        return TranslateLanguage.spanish;
      case 'fr':
        return TranslateLanguage.french;
      case 'it':
        return TranslateLanguage.italian;
      case 'pt':
        return TranslateLanguage.portuguese;
      case 'ru':
        return TranslateLanguage.russian;
      case 'zh':
        return TranslateLanguage.chinese;
      case 'ko':
        return TranslateLanguage.korean;
      case 'ar':
        return TranslateLanguage.arabic;
      case 'hi':
        return TranslateLanguage.hindi;
      case 'id':
        return TranslateLanguage.indonesian;
      case 'ms':
        return TranslateLanguage.malay;
      case 'nl':
        return TranslateLanguage.dutch;
      case 'pl':
        return TranslateLanguage.polish;
      case 'tr':
        return TranslateLanguage.turkish;
      case 'vi':
        return TranslateLanguage.vietnamese;
      case 'th':
        return TranslateLanguage.thai;
      default:
        return TranslateLanguage.english;
    }
  }

  Future<void> _stopListening() async {
    _userInitiatedStop = true;
    await _speech.stop();
    if (mounted) setState(() => _isListening = false);
  }

  void _clearTranscription() {
    setState(() {
      _lastWords = '';
      _sessionBase = '';
    });
  }

  Future<void> _copyToClipboard() async {
    if (_lastWords.trim().isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _lastWords));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Copied to clipboard')),
    );
  }

  void _openLanguagePicker() {
    if (_locales.isEmpty) return;
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) {
        return SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Text(
                  'Choose language',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: _locales.length,
                  itemBuilder: (context, index) {
                    final locale = _locales[index];
                    final selected = locale.localeId == _selectedLocaleId;
                    return ListTile(
                      title: Text(locale.name),
                      subtitle: Text(locale.localeId),
                      trailing: selected
                          ? const Icon(Icons.check, color: Colors.teal)
                          : null,
                      onTap: () {
                        setState(() => _selectedLocaleId = locale.localeId);
                        Navigator.of(context).pop();
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _promptSaveWithCategory({String? overrideText}) async {
    final text = (overrideText ?? _lastWords).trim();
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Nothing to save')),
      );
      return;
    }
    final selected = await showModalBottomSheet<NoteCategory>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Save to category',
                      style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 4),
                  Text('Last used: ' + noteCategoryToString(_lastChosenCategory)),
                ],
              ),
            ),
            ListTile(
              leading: const Icon(Icons.work_outline),
              title: const Text('Work'),
              onTap: () => Navigator.pop(ctx, NoteCategory.work),
            ),
            ListTile(
              leading: const Icon(Icons.school_outlined),
              title: const Text('School'),
              onTap: () => Navigator.pop(ctx, NoteCategory.school),
            ),
            ListTile(
              leading: const Icon(Icons.lightbulb_outline),
              title: const Text('Ideas'),
              onTap: () => Navigator.pop(ctx, NoteCategory.ideas),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
    if (selected == null) return;
    await _saveToCategory(selected, showSnack: true, overrideText: text);
  }

  Future<void> _saveToCategory(NoteCategory category, {bool showSnack = true, String? overrideText}) async {
    final text = (overrideText ?? _lastWords).trim();
    if (text.isEmpty) {
      if (showSnack && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Nothing to save')),
        );
      }
      return;
    }
    _lastChosenCategory = category;

    final toCode = _baseLangFromLocaleId(_selectedLocaleId) ?? 'en';
    final item = HistoryItem(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      createdAt: DateTime.now(),
      from: _translateFromCode,
      to: toCode,
      original: text,
      translated: (_translatedText ?? '').trim(),
      category: category,
    );
    await _historyRepo.add(item);
    if (showSnack && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Saved to ${noteCategoryToString(category)}')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      drawer: Drawer(
        width: math.min(MediaQuery.of(context).size.width * 0.95, 520),
        child: SafeArea(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const DrawerHeader(
                child: Align(
                  alignment: Alignment.bottomLeft,
                  child: Text('Menu',
                      style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700)),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.record_voice_over),
                title: const Text('Speech to Text'),
                onTap: () {
                  Navigator.of(context).pop();
                },
              ),
              ListTile(
                leading: const Icon(Icons.volume_up_outlined),
                title: const Text('Text to Speech'),
                onTap: () {
                  Navigator.of(context).pop();
                  Navigator.of(context).pushNamed('/tts');
                },
              ),
            ],
          ),
        ),
      ),
      appBar: AppBar(
        title: const Text('Speech to Text'),
        actions: [
          IconButton(
            tooltip: 'History',
            icon: const Icon(Icons.history),
            onPressed: () {
              Navigator.of(context).push(
                MaterialPageRoute(builder: (_) => const HistoryScreen()),
              );
            },
          ),
          if (_locales.isNotEmpty)
            IconButton(
              tooltip: 'Change language',
              onPressed: _openLanguagePicker,
              icon: const Icon(Icons.language),
            ),
        ],
      ),
      body: Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              scheme.surface.withOpacity(0.0),
              scheme.surfaceVariant.withOpacity(0.35),
            ],
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(16.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Chip(
                    avatar: Icon(
                      _speechEnabled ? Icons.mic : Icons.mic_off,
                      color: _speechEnabled ? Colors.green : Colors.red,
                      size: 18,
                    ),
                    label: Text(
                      _speechEnabled ? 'Speech available' : 'Speech not available',
                    ),
                  ),
                  Chip(
                    label: Text(
                      _isListening ? 'Listening…' : (_status.isEmpty ? 'Idle' : _status),
                      style: const TextStyle(fontWeight: FontWeight.w500),
                    ),
                  ),
                  if (_selectedLocaleId != null)
                    Chip(
                      avatar: const Icon(Icons.language, size: 18),
                      label: Text(_locales.firstWhere(
                        (l) => l.localeId == _selectedLocaleId,
                        orElse: () => _locales.first,
                      ).name),
                    ),
                  const SizedBox(width: 6),
                  FilledButton.tonalIcon(
                    onPressed: () => _promptSaveWithCategory(),
                    icon: const Icon(Icons.save_outlined),
                    label: const Text('Save'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                title: const Text('Translate recognized text'),
                subtitle: Text(
                  'From: ${_translateFromCode.toUpperCase()}  →  To: '
                  '${_baseLangFromLocaleId(_selectedLocaleId)?.toUpperCase() ?? '—'}',
                ),
                value: _translateEnabled,
                onChanged: (v) async {
                  setState(() {
                    _translateEnabled = v;
                  });
                  if (!v) {
                    await _translator?.close();
                    _translator = null;
                    setState(() => _translatedText = null);
                  } else {
                    _scheduleTranslate();
                  }
                },
              ),
              Expanded(
                child: Card(
                  elevation: 1,
                  clipBehavior: Clip.antiAlias,
                  surfaceTintColor: scheme.primary,
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          scheme.surface,
                          scheme.surfaceVariant.withOpacity(0.6),
                        ],
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: SingleChildScrollView(
                        child: SelectableText(
                          _lastWords.isEmpty
                              ? 'Transcription will appear here.'
                              : _lastWords,
                          style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                                height: 1.4,
                              ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              if (_translateEnabled)
                Padding(
                  padding: const EdgeInsets.only(top: 8.0),
                  child: Card(
                    elevation: 0,
                    color: scheme.surfaceVariant.withOpacity(0.4),
                    child: Padding(
                      padding: const EdgeInsets.all(12.0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Translated',
                              style: Theme.of(context)
                                  .textTheme
                                  .titleSmall
                                  ?.copyWith(fontWeight: FontWeight.w600)),
                          const SizedBox(height: 6),
                          SelectableText(
                            (_translatedText == null || _translatedText!.isEmpty)
                                ? '—'
                                : _translatedText!,
                            style: Theme.of(context)
                                .textTheme
                                .bodyLarge
                                ?.copyWith(height: 1.4),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              const SizedBox(height: 16),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      width: _isListening ? 120 : 100,
                      height: _isListening ? 120 : 100,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        boxShadow: _isListening
                            ? [
                                BoxShadow(
                                  color: scheme.primary.withOpacity(0.35),
                                  blurRadius: 30,
                                  spreadRadius: 6,
                                ),
                              ]
                            : [],
                      ),
                      child: FilledButton.tonal(
                        style: FilledButton.styleFrom(
                          shape: const CircleBorder(),
                          padding: EdgeInsets.zero,
                        ),
                        onPressed: !_speechEnabled
                            ? null
                            : () {
                                if (_isListening) {
                                  _stopListening();
                                } else {
                                  _startListening();
                                }
                              },
                        child: Icon(
                          _isListening ? Icons.stop : Icons.mic,
                          size: 44,
                        ),
                      ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: _lastWords.trim().isEmpty ? null : _copyToClipboard,
                    icon: const Icon(Icons.copy),
                    label: const Text('Copy'),
                  ),
                  const SizedBox(width: 12),
                  OutlinedButton.icon(
                    onPressed: _lastWords.trim().isEmpty ? null : _clearTranscription,
                    icon: const Icon(Icons.clear),
                    label: const Text('Clear'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.center,
                child: Text(
                  _status.isEmpty ? '' : 'Status: $_status',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
