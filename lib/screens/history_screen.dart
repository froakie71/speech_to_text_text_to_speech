import 'package:flutter/material.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:pdf/pdf.dart';
import 'package:printing/printing.dart';
import 'package:flutter/services.dart';

import '../models/history_item.dart';
import '../services/history_repository.dart';

class HistoryScreen extends StatefulWidget {
  const HistoryScreen({super.key});

  @override
  State<HistoryScreen> createState() => _HistoryScreenState();
}

class _HistoryScreenState extends State<HistoryScreen> {
  final _repo = HistoryRepository();
  List<HistoryItem> _items = [];
  NoteCategory? _filter; // null = all

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final items = await _repo.load();
    setState(() {
      _items = items..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    });
  }

  Future<void> _clearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Clear history'),
        content: const Text('This will remove all saved notes.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Clear all')),
        ],
      ),
    );
    if (ok != true) return;
    await _repo.clear();
    await _load();
  }

  Future<void> _delete(String id) async {
    await _repo.delete(id);
    await _load();
  }

  Iterable<HistoryItem> get _filtered => _filter == null
      ? _items
      : _items.where((e) => e.category == _filter);

  String _formatTs(DateTime dt) {
    final d = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('History'),
        actions: [
          IconButton(
            tooltip: 'Clear all',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: _items.isEmpty ? null : _clearAll,
          )
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
            child: Wrap(
              spacing: 8,
              children: [
                ChoiceChip(
                  label: const Text('All'),
                  selected: _filter == null,
                  onSelected: (_) => setState(() => _filter = null),
                ),
                ChoiceChip(
                  avatar: const Icon(Icons.work_outline, size: 16),
                  label: const Text('Work'),
                  selected: _filter == NoteCategory.work,
                  onSelected: (_) => setState(() => _filter = NoteCategory.work),
                ),
                ChoiceChip(
                  avatar: const Icon(Icons.school_outlined, size: 16),
                  label: const Text('School'),
                  selected: _filter == NoteCategory.school,
                  onSelected: (_) => setState(() => _filter = NoteCategory.school),
                ),
                ChoiceChip(
                  avatar: const Icon(Icons.lightbulb_outline, size: 16),
                  label: const Text('Ideas'),
                  selected: _filter == NoteCategory.ideas,
                  onSelected: (_) => setState(() => _filter = NoteCategory.ideas),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: _items.isEmpty
                ? const Center(child: Text('No saved notes yet.'))
                : ListView.builder(
                    itemCount: _filtered.length,
                    itemBuilder: (context, index) {
                      final item = _filtered.elementAt(index);
                      return Card(
                        margin: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                        child: Padding(
                          padding: const EdgeInsets.all(12.0),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 120),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    _categoryIcon(item.category),
                                    const SizedBox(width: 10),
                                    Expanded(
                                      child: Text(
                                        item.original,
                                        style: const TextStyle(fontSize: 16, height: 1.35),
                                      ),
                                    ),
                                  ],
                                ),
                                if (item.translated.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  Text(
                                    '“${item.translated}”',
                                    style: const TextStyle(color: Colors.black87, height: 1.35),
                                  ),
                                ],
                                const SizedBox(height: 8),
                                Text(
                                  _formatTs(item.createdAt),
                                  style: const TextStyle(color: Colors.black54, fontSize: 12),
                                ),
                                const SizedBox(height: 8),
                                Align(
                                  alignment: Alignment.bottomRight,
                                  child: Wrap(
                                    spacing: 4,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      OutlinedButton.icon(
                                        onPressed: () => _exportItemAsPdf(item),
                                        icon: const Icon(Icons.picture_as_pdf),
                                        label: const Text('Export PDF'),
                                      ),
                                      IconButton(
                                        tooltip: 'Delete',
                                        icon: const Icon(Icons.delete_outline),
                                        onPressed: () => _delete(item.id),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _categoryIcon(NoteCategory c) {
    switch (c) {
      case NoteCategory.work:
        return const CircleAvatar(radius: 16, child: Icon(Icons.work_outline));
      case NoteCategory.school:
        return const CircleAvatar(radius: 16, child: Icon(Icons.school_outlined));
      case NoteCategory.ideas:
        return const CircleAvatar(radius: 16, child: Icon(Icons.lightbulb_outline));
    }
  }

  Future<void> _exportItemAsPdf(HistoryItem item) async {
    // Build a simple PDF using package:pdf default fonts
    final doc = pw.Document();
    final ts = _formatTs(item.createdAt);
    final bold = pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold);
    final normal = const pw.TextStyle(fontSize: 12);

    doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        build: (context) => pw.Container(
          padding: const pw.EdgeInsets.all(24),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text('Speech-to-Text Note', style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 8),
              pw.Text('Created: $ts', style: normal),
              pw.Text('Category: ${noteCategoryToString(item.category)}', style: normal),
              pw.Text('From: ${item.from.toUpperCase()}  →  To: ${item.to.toUpperCase()}', style: normal),
              pw.SizedBox(height: 18),
              pw.Text('Original', style: bold),
              pw.SizedBox(height: 6),
              pw.Text(item.original, style: normal),
              if (item.translated.isNotEmpty) ...[
                pw.SizedBox(height: 16),
                pw.Text('Translated', style: bold),
                pw.SizedBox(height: 6),
                pw.Text(item.translated, style: normal),
              ],
            ],
          ),
        ),
      ),
    );

    final bytes = await doc.save();
    final filename = 'note_${item.createdAt.toIso8601String().replaceAll(':', '-')}.pdf';
    try {
      await Printing.sharePdf(bytes: bytes, filename: filename);
    } on MissingPluginException {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('PDF sharing plugin not available. Please stop and rerun the app after flutter pub get.'),
        ),
      );
    }
  }
}
