import 'dart:async';
import 'dart:typed_data';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart' as fp;
import 'package:flutter_tts/flutter_tts.dart' as tts;
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart' as ja;
import 'package:path_provider/path_provider.dart' as pp;
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart' as xml_parser;

import '../models/tts_item.dart';
import '../services/tts_repository.dart';

class TtsScreen extends StatefulWidget {
  const TtsScreen({super.key});

  @override
  State<TtsScreen> createState() => _TtsScreenState();
}

class _TtsScreenState extends State<TtsScreen> with SingleTickerProviderStateMixin {
  final _tts = tts.FlutterTts();
  final _textCtl = TextEditingController();
  final _repo = TtsRepository();
  final _player = ja.AudioPlayer();

  List<String> _languages = [];
  String? _selectedLanguage; // e.g., en-US

  List<Map<String, dynamic>> _voices = [];
  Map<String, dynamic>? _selectedVoice;

  // Gender filter: any/male/female
  String _gender = 'Any';

  double _rate = 0.45; // 0.0 - 1.0
  double _pitch = 1.0; // 0.5 - 2.0 typical
  double _volume = 1.0; // 0.0 - 1.0

  bool _isSpeaking = false;
  bool _isPaused = false;

  // Progress highlighting
  int _hlStart = -1;
  int _hlEnd = -1;

  // History & library
  List<TtsItem> _items = [];
  String _search = '';

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _textCtl.dispose();
    _player.dispose();
    _tts.stop();
    super.dispose();
  }

  Future<void> _init() async {
    // Configure TTS callbacks
    await _tts.awaitSpeakCompletion(true);
    _tts.setStartHandler(() {
      if (!mounted) return;
      setState(() {
        _isSpeaking = true;
        _isPaused = false;
      });
    });
    _tts.setCompletionHandler(() {
      if (!mounted) return;
      setState(() {
        _isSpeaking = false;
        _isPaused = false;
        _hlStart = -1;
        _hlEnd = -1;
      });
    });
    _tts.setCancelHandler(() {
      if (!mounted) return;
      setState(() {
        _isSpeaking = false;
        _isPaused = false;
        _hlStart = -1;
        _hlEnd = -1;
      });
    });
    // Progress handler (iOS/Android)
    _tts.setProgressHandler((String text, int start, int end, String word) {
      if (!mounted) return;
      setState(() {
        _hlStart = start;
        _hlEnd = end;
      });
    });

    // Load languages and voices
    try {
      final langs = await _tts.getLanguages;
      final voices = await _tts.getVoices;
      // Normalize voice maps
      final voiceMaps = <Map<String, dynamic>>[];
      for (final v in voices) {
        if (v is Map) {
          voiceMaps.add(v.map((key, value) => MapEntry(key.toString(), value)));
        } else {
          voiceMaps.add({'name': v.toString()});
        }
      }
      setState(() {
        _languages = (langs as List).map((e) => e.toString()).toList()..sort();
        _voices = voiceMaps;
        _selectedLanguage = _pickDefaultLanguage(_languages);
      });
      if (_selectedLanguage != null) {
        await _tts.setLanguage(_selectedLanguage!);
      }
    } catch (_) {
      // ignore, show UI with defaults
    }

    await _loadItems();
  }

  String _pickDefaultLanguage(List<String> langs) {
    const prefs = ['en-US', 'en-GB', 'en_AU', 'en'];
    for (final p in prefs) {
      final match = langs.firstWhere(
        (l) => l.toLowerCase() == p.toLowerCase(),
        orElse: () => '',
      );
      if (match.isNotEmpty) return match;
    }
    return langs.isNotEmpty ? langs.first : 'en-US';
  }

  Future<void> _loadItems() async {
    final items = await _repo.loadAll();
    setState(() {
      _items = items;
    });
  }

  List<Map<String, dynamic>> get _filteredVoices {
    final lang = _selectedLanguage;
    final g = _gender.toLowerCase();
    return _voices.where((v) {
      final locale = (v['locale'] ?? v['language'] ?? '').toString();
      bool ok = lang == null || locale.isEmpty || locale == lang;
      if (!ok) return false;
      if (g == 'any') return true;
      final name = (v['name'] ?? '').toString().toLowerCase();
      final gender = (v['gender'] ?? '').toString().toLowerCase();
      if (g == 'male') {
        return name.contains('male') || gender.contains('male') || name.contains('#m');
      } else if (g == 'female') {
        return name.contains('female') || gender.contains('female') || name.contains('#f');
      }
      return true;
    }).toList();
  }

  Future<void> _applyVoiceSettings() async {
    await _tts.setVolume(_volume);
    await _tts.setSpeechRate(_rate);
    await _tts.setPitch(_pitch);
    if (_selectedLanguage != null) {
      await _tts.setLanguage(_selectedLanguage!);
    }
    if (_selectedVoice != null) {
      try {
        await _tts.setVoice(_voiceMapForTts(_selectedVoice!));
      } catch (_) {
        // Some engines may fail if voice structure not supported
      }
    }
  }

  Future<void> _speak() async {
    final text = _textCtl.text.trim();
    if (text.isEmpty) return;
    await _applyVoiceSettings();
    await _tts.stop();

    // Save history entry immediately
    final item = TtsItem(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      createdAt: DateTime.now(),
      text: text,
      language: _selectedLanguage,
      voiceName: _selectedVoice?['name']?.toString(),
    );
    await _repo.add(item);
    await _loadItems();

    await _tts.speak(text);
  }

  Future<void> _pauseOrResume() async {
    if (!_isSpeaking) return;
    if (!_isPaused) {
      final res = await _tts.pause();
      if (res == 1) {
        setState(() => _isPaused = true);
      }
    } else {
      // flutter_tts v3.x does not provide resume(); approximate by restarting
      // from the last known progress position (_hlEnd)
      await _tts.stop();
      await _applyVoiceSettings();
      final full = _textCtl.text.trim();
      final start = _hlEnd.clamp(0, full.length);
      final remaining = full.substring(start);
      await _tts.speak(remaining.isEmpty ? full : remaining);
      setState(() => _isPaused = false);
    }
  }

  Future<void> _stop() async {
    await _tts.stop();
    setState(() {
      _isSpeaking = false;
      _isPaused = false;
      _hlStart = -1;
      _hlEnd = -1;
    });
  }

  Future<void> _synthesizeToFile() async {
    if (kIsWeb) {
      _showSnack('Saving to audio file is not supported on Web');
      return;
    }
    final text = _textCtl.text.trim();
    if (text.isEmpty) return;

    await _applyVoiceSettings();

    try {
      final fullPath = await _saveAudioToAppDir(text);
      await _attachFileToLatest(fullPath);
      _showSnack('Saved TTS to file');
    } catch (e) {
      _showSnack('Save failed: $e');
    }
  }

  Future<void> _attachFileToLatest(String path) async {
    final items = await _repo.loadAll();
    if (items.isNotEmpty) {
      // If path is relative, try to resolve to an absolute path
      String pathToSave = path;
      if (!path.startsWith('file:') && !p.isAbsolute(path)) {
        final resolved = await _resolveSavedFile(path);
        if (resolved != null) pathToSave = resolved;
      }
      final last = items.first;
      final updated = last.copyWith(audioPath: pathToSave);
      await _repo.update(updated);
      await _loadItems();
    }
  }

  Future<void> _pickDocx() async {
    try {
      final result = await fp.FilePicker.platform.pickFiles(type: fp.FileType.custom, allowedExtensions: ['docx'], withData: true);
      if (result == null || result.files.isEmpty) return;
      final file = result.files.first;
      final bytes = file.bytes;
      if (bytes == null) {
        _showSnack('Could not read file data');
        return;
      }
      final text = _extractDocxText(bytes);
      if (text.trim().isEmpty) {
        _showSnack('Could not extract text from DOCX');
        return;
      }
      setState(() {
        _textCtl.text = text;
      });
    } catch (e) {
      _showSnack('DOCX import failed: $e');
    }
  }

  Future<void> _pickPdf() async {
    try {
      final result = await fp.FilePicker.platform.pickFiles(type: fp.FileType.custom, allowedExtensions: ['pdf'], withData: true);
      if (result == null || result.files.isEmpty) return;
      // Currently not implemented cross-platform in this build
      _showSnack('PDF import is not yet implemented in this build.');
    } catch (e) {
      _showSnack('PDF import failed: $e');
    }
  }

  Future<void> _readFromUrl() async {
    final url = await _promptForUrl();
    if (url == null) return;
    try {
      final res = await http.get(Uri.parse(url));
      if (res.statusCode != 200) {
        _showSnack('Failed to fetch page: HTTP ${res.statusCode}');
        return;
      }
      final doc = html_parser.parse(res.body);
      final buffer = StringBuffer();
      for (final h in doc.querySelectorAll('h1, h2, h3, h4, h5, h6')) {
        final txt = h.text.trim();
        if (txt.isNotEmpty) buffer.writeln(txt);
      }
      for (final p in doc.querySelectorAll('p')) {
        final txt = p.text.trim();
        if (txt.isNotEmpty) buffer.writeln('\n$txt');
      }
      final text = buffer.toString().trim();
      if (text.isEmpty) {
        _showSnack('No readable text found at URL');
        return;
      }
      setState(() {
        _textCtl.text = text;
      });
    } catch (e) {
      _showSnack('Failed to read URL: $e');
    }
  }

  String _extractDocxText(Uint8List bytes) {
    try {
      final archive = ZipDecoder().decodeBytes(bytes);
      final entry = archive.files.firstWhere(
        (f) => f.name == 'word/document.xml',
        orElse: () => ArchiveFile('none', 0, <int>[]),
      );
      final content = entry.content as List<int>;
      if (content.isEmpty) return '';
      final xmlStr = String.fromCharCodes(content);
      final doc = xml_parser.XmlDocument.parse(xmlStr);
      final texts = doc.findAllElements('w:t');
      final buffer = StringBuffer();
      for (final t in texts) {
        buffer.write(t.text);
        buffer.write(' ');
      }
      return buffer.toString();
    } catch (_) {
      return '';
    }
  }

  Future<String?> _promptForUrl() async {
    final ctl = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Read web page'),
        content: TextField(
          controller: ctl,
          decoration: const InputDecoration(hintText: 'https://example.com/article'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text.trim()), child: const Text('Load')),
        ],
      ),
    );
    return url;
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  List<TtsItem> get _filteredItems {
    final q = _search.trim().toLowerCase();
    if (q.isEmpty) return _items;
    return _items.where((e) => e.text.toLowerCase().contains(q) || (e.voiceName ?? '').toLowerCase().contains(q)).toList();
  }

  List<TtsItem> get _libraryItems => _items.where((e) => (e.audioPath ?? '').isNotEmpty).toList();

  Future<void> _toggleFavorite(TtsItem it) async {
    await _repo.toggleFavorite(it.id);
    await _loadItems();
  }

  Future<void> _deleteItem(TtsItem it) async {
    await _repo.delete(it.id);
    await _loadItems();
  }

  Future<void> _playItem(TtsItem it) async {
    final path = it.audioPath;
    if (path == null || path.isEmpty) return;
    try {
      await _player.stop();
      if (path.startsWith('http://') || path.startsWith('https://')) {
        await _player.setUrl(path);
        await _player.play();
        return;
      }

      // Resolve local paths. Support legacy relative filenames saved before this fix.
      final candidates = await _candidatePaths(path);
      for (final fp in candidates) {
        debugPrint('[TTS] Trying file path: ' + fp);
        if (await _trySetFilePath(fp)) {
          await _player.play();
          return;
        }
      }
      // If we got here, we could not locate the file. Offer a resave into app dir.
      debugPrint('[TTS] Could not locate file for saved path: ' + path);
      await _resaveAndPlay(it);
      return;
    } catch (e) {
      _showSnack('Playback failed: $e');
    }
  }

  Future<bool> _trySetFilePath(String filePath) async {
    try {
      if (!File(filePath).existsSync()) return false;
      await _player.setFilePath(filePath);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<List<String>> _candidatePaths(String savedPath) async {
    // If already absolute or a file URI, use directly
    if (savedPath.startsWith('file:')) {
      return [Uri.parse(savedPath).toFilePath()];
    }
    if (p.isAbsolute(savedPath)) {
      return [savedPath];
    }
    // Try common app directories for legacy relative filenames
    final dirs = await _possibleDirs();
    final paths = dirs.map((d) => p.join(d.path, savedPath)).toList();
    return paths;
  }

  Future<String?> _resolveSavedFile(String fileName) async {
    final dirs = await _possibleDirs();
    for (final d in dirs) {
      final full = p.join(d.path, fileName);
      if (await File(full).exists()) return full;
    }
    return null;
  }

  Future<List<Directory>> _possibleDirs() async {
    final List<Directory> dirs = [];
    try { dirs.add(await pp.getApplicationDocumentsDirectory()); } catch (_) {}
    try { dirs.add(await pp.getApplicationSupportDirectory()); } catch (_) {}
    try { dirs.add(await pp.getTemporaryDirectory()); } catch (_) {}
    // External storage locations (Android)
    try {
      final external = await pp.getExternalStorageDirectory();
      if (external != null) dirs.add(external);
    } catch (_) {}
    try {
      final caches = await pp.getExternalCacheDirectories();
      if (caches != null) dirs.addAll(caches);
    } catch (_) {}
    try {
      final downloads = await pp.getExternalStorageDirectories(type: pp.StorageDirectory.downloads);
      if (downloads != null) dirs.addAll(downloads);
    } catch (_) {}
    try {
      final music = await pp.getExternalStorageDirectories(type: pp.StorageDirectory.music);
      if (music != null) dirs.addAll(music);
    } catch (_) {}
    return dirs;
  }

  Future<String> _saveAudioToAppDir(String text) async {
    final dir = await pp.getApplicationDocumentsDirectory();
    final fullPath = p.join(dir.path, 'tts_${DateTime.now().millisecondsSinceEpoch}.wav');
    try {
      await _tts.synthesizeToFile(text, fullPath);
      // Give the system a moment to finalize the file
      await Future.delayed(const Duration(milliseconds: 200));
      if (await File(fullPath).exists()) {
        debugPrint('[TTS] Saved to app dir: ' + fullPath);
        return fullPath;
      }
      debugPrint('[TTS] File not found after synthesize at: ' + fullPath + ' (engine may ignore absolute paths)');
    } catch (e) {
      // Fallback to engine-chosen location with a simple filename; then resolve it.
      debugPrint('[TTS] Absolute synthesize failed: ' + e.toString());
    }
    // Try simple file name
    final fileName = 'tts_${DateTime.now().millisecondsSinceEpoch}.wav';
    await _tts.synthesizeToFile(text, fileName);
    await Future.delayed(const Duration(milliseconds: 200));
    final resolved = await _resolveSavedFile(fileName);
    debugPrint('[TTS] Saved using simple filename, resolved: ' + (resolved ?? fileName));
    return resolved ?? fileName; // may remain relative; playback path resolver will try candidates
  }

  Future<void> _resaveAndPlay(TtsItem it) async {
    try {
      final newPath = await _saveAudioToAppDir(it.text);
      await _repo.update(it.copyWith(audioPath: newPath));
      await _loadItems();
      // Try to play immediately
      await _player.stop();
      final candidates = p.isAbsolute(newPath) ? [newPath] : await _candidatePaths(newPath);
      bool played = false;
      for (final fp in candidates) {
        if (await _trySetFilePath(fp)) {
          await _player.play();
          played = true;
          break;
        }
      }
      if (played) {
        _showSnack('Audio re-saved for playback');
        return;
      }
      // If still not playable, fall back to speaking directly
      debugPrint('[TTS] Could not play re-saved file, falling back to speak');
      await _tts.stop();
      await _applyVoiceSettings();
      await _tts.speak(it.text);
      _showSnack('Playing via TTS (file playback unavailable)');
    } catch (e) {
      debugPrint('[TTS] Resave failed: ' + e.toString());
      // Last resort: speak directly
      try {
        await _tts.stop();
        await _applyVoiceSettings();
        await _tts.speak(it.text);
        _showSnack('Playing via TTS (file playback unavailable)');
      } catch (_) {
        _showSnack('Could not play audio');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Text to Speech'),
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Speak', icon: Icon(Icons.record_voice_over)),
              Tab(text: 'History', icon: Icon(Icons.history)),
              Tab(text: 'Library', icon: Icon(Icons.library_music)),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _buildSpeakTab(scheme),
            _buildHistoryTab(scheme),
            _buildLibraryTab(scheme),
          ],
        ),
      ),
    );
  }

  Widget _buildSpeakTab(ColorScheme scheme) {
    final richText = _buildHighlightedText();
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: ListView(
        children: [
          Row(
            children: [
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _pickDocx,
                  icon: const Icon(Icons.description_outlined),
                  label: const Text('Import DOCX'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _pickPdf,
                  icon: const Icon(Icons.picture_as_pdf),
                  label: const Text('Import PDF'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _readFromUrl,
                  icon: const Icon(Icons.public),
                  label: const Text('Read URL'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(12.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Text to read', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _textCtl,
                    minLines: 6,
                    maxLines: 12,
                    decoration: const InputDecoration(
                      hintText: 'Paste or type text here... ',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (richText != null) ...[
                    const Text('Speaking progress', style: TextStyle(fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: scheme.surfaceVariant.withOpacity(0.35),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: richText,
                    ),
                  ],
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Card(
            clipBehavior: Clip.antiAlias,
            child: Padding(
              padding: const EdgeInsets.all(12.0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Voice settings', style: TextStyle(fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  Wrap(
                    runSpacing: 8,
                    spacing: 12,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(
                        width: 220,
                        child: DropdownButtonFormField<String>(
                          value: _selectedLanguage,
                          items: _languages
                              .map((l) => DropdownMenuItem(value: l, child: Text(l)))
                              .toList(),
                          onChanged: (v) async {
                            setState(() {
                              _selectedLanguage = v;
                              _selectedVoice = null;
                            });
                            if (v != null) await _tts.setLanguage(v);
                          },
                          decoration: const InputDecoration(labelText: 'Language & accent'),
                        ),
                      ),
                      SizedBox(
                        width: 180,
                        child: DropdownButtonFormField<String>(
                          value: _gender,
                          items: const [
                            DropdownMenuItem(value: 'Any', child: Text('Any gender')),
                            DropdownMenuItem(value: 'Male', child: Text('Male')),
                            DropdownMenuItem(value: 'Female', child: Text('Female')),
                          ],
                          onChanged: (v) => setState(() {
                            _gender = v ?? 'Any';
                            _selectedVoice = null;
                          }),
                          decoration: const InputDecoration(labelText: 'Gender'),
                        ),
                      ),
                      SizedBox(
                        width: 260,
                        child: DropdownButtonFormField<Map<String, dynamic>>(
                          value: _selectedVoice,
                          items: _filteredVoices
                              .map((m) => DropdownMenuItem(
                                    value: m,
                                    child: Text(_voiceLabel(m)),
                                  ))
                              .toList(),
                          onChanged: (v) async {
                            setState(() => _selectedVoice = v);
                            if (v != null) {
                              try {
                                await _tts.setVoice(_voiceMapForTts(v));
                              } catch (_) {}
                            }
                          },
                          decoration: const InputDecoration(labelText: 'Voice'),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  _slider('Rate', _rate, 0.1, 1.0, (v) => setState(() => _rate = v), helper: 'Lower is slower'),
                  _slider('Pitch', _pitch, 0.5, 2.0, (v) => setState(() => _pitch = v), helper: '1.0 is normal'),
                  _slider('Volume', _volume, 0.0, 1.0, (v) => setState(() => _volume = v)),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _speak,
                  icon: const Icon(Icons.play_arrow),
                  label: const Text('Speak'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _isSpeaking ? _pauseOrResume : null,
                  icon: Icon(_isPaused ? Icons.play_arrow : Icons.pause),
                  label: Text(_isPaused ? 'Resume' : 'Pause'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.tonalIcon(
                  onPressed: _isSpeaking ? _stop : null,
                  icon: const Icon(Icons.stop),
                  label: const Text('Stop'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          FilledButton.tonalIcon(
            onPressed: _synthesizeToFile,
            icon: const Icon(Icons.save_alt),
            label: const Text('Save as audio (MP3/WAV where available)'),
          ),
          const SizedBox(height: 6),
          Text(
            'Note: File export availability varies by platform/device TTS engine.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }

  Widget? _buildHighlightedText() {
    if (_hlStart < 0 || _hlEnd <= _hlStart || _textCtl.text.isEmpty) return null;
    final text = _textCtl.text;
    final start = _hlStart.clamp(0, text.length);
    final end = _hlEnd.clamp(start, text.length);
    return RichText(
      text: TextSpan(
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(height: 1.4),
        children: [
          TextSpan(text: text.substring(0, start)),
          WidgetSpan(
            child: Container(
              color: Colors.yellowAccent.withOpacity(0.6),
              child: Text(text.substring(start, end), style: Theme.of(context).textTheme.bodyMedium),
            ),
          ),
          TextSpan(text: text.substring(end)),
        ],
      ),
    );
  }

  Widget _slider(String label, double value, double min, double max, ValueChanged<double> onChanged, {String? helper}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(width: 8),
            Text(value.toStringAsFixed(2), style: TextStyle(color: Theme.of(context).colorScheme.primary)),
            if (helper != null) ...[
              const SizedBox(width: 8),
              Text('($helper)', style: Theme.of(context).textTheme.bodySmall),
            ]
          ],
        ),
        Slider(
          value: value,
          min: min,
          max: max,
          onChanged: onChanged,
        ),
      ],
    );
  }

  Map<String, String> _voiceMapForTts(Map<String, dynamic> v) {
    final name = (v['name'] ?? '').toString();
    final locale = (v['locale'] ?? v['language'] ?? '').toString();
    final map = <String, String>{};
    if (name.isNotEmpty) map['name'] = name;
    if (locale.isNotEmpty) map['locale'] = locale;
    return map;
  }

  String _voiceLabel(Map<String, dynamic> v) {
    final name = (v['name'] ?? '').toString();
    final locale = (v['locale'] ?? v['language'] ?? '').toString();
    return [name, if (locale.isNotEmpty) '($locale)'].join(' ');
  }

  Widget _buildHistoryTab(ColorScheme scheme) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: TextField(
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Search history…',
              border: OutlineInputBorder(),
            ),
            onChanged: (v) => setState(() => _search = v),
          ),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: _filteredItems.isEmpty
              ? const Center(child: Text('No history yet.'))
              : ListView.builder(
                  itemCount: _filteredItems.length,
                  itemBuilder: (context, index) {
                    final it = _filteredItems[index];
                    return ListTile(
                      leading: IconButton(
                        icon: Icon(it.favorite ? Icons.star : Icons.star_border),
                        onPressed: () => _toggleFavorite(it),
                      ),
                      title: Text(
                        it.text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text('${it.language ?? '—'} • ${it.voiceName ?? 'default'}'),
                      trailing: Wrap(
                        spacing: 4,
                        children: [
                          IconButton(
                            tooltip: 'Load',
                            icon: const Icon(Icons.file_download),
                            onPressed: () {
                              setState(() => _textCtl.text = it.text);
                              DefaultTabController.of(context).animateTo(0);
                            },
                          ),
                          IconButton(
                            tooltip: 'Delete',
                            icon: const Icon(Icons.delete_outline),
                            onPressed: () => _deleteItem(it),
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildLibraryTab(ColorScheme scheme) {
    final lib = _libraryItems;
    return lib.isEmpty
        ? const Center(child: Text('No audio files saved yet.'))
        : ListView.builder(
            itemCount: lib.length,
            itemBuilder: (context, index) {
              final it = lib[index];
              return ListTile(
                leading: const Icon(Icons.audiotrack),
                title: Text(
                  it.text,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                subtitle: Text(it.audioPath ?? ''),
                trailing: Wrap(
                  spacing: 4,
                  children: [
                    IconButton(
                      tooltip: 'Play',
                      icon: const Icon(Icons.play_arrow),
                      onPressed: () => _playItem(it),
                    ),
                    IconButton(
                      tooltip: 'Delete',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _deleteItem(it),
                    ),
                  ],
                ),
              );
            },
          );
  }
}

