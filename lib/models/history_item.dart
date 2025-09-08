import 'package:flutter/foundation.dart';

/// Categories for saved notes
enum NoteCategory { work, school, ideas }

String noteCategoryToString(NoteCategory c) => describeEnum(c);

NoteCategory noteCategoryFromString(String s) {
  final value = s.toLowerCase().trim();
  switch (value) {
    case 'work':
      return NoteCategory.work;
    case 'school':
      return NoteCategory.school;
    case 'ideas':
    default:
      return NoteCategory.ideas;
  }
}

class HistoryItem {
  final String id;
  final DateTime createdAt;
  final String from; // source language code (e.g. 'en')
  final String to; // target language code (e.g. 'fr')
  final String original; // recognized text
  final String translated; // translated text (may be empty)
  final NoteCategory category;

  const HistoryItem({
    required this.id,
    required this.createdAt,
    required this.from,
    required this.to,
    required this.original,
    required this.translated,
    required this.category,
  });

  HistoryItem copyWith({
    String? id,
    DateTime? createdAt,
    String? from,
    String? to,
    String? original,
    String? translated,
    NoteCategory? category,
  }) {
    return HistoryItem(
      id: id ?? this.id,
      createdAt: createdAt ?? this.createdAt,
      from: from ?? this.from,
      to: to ?? this.to,
      original: original ?? this.original,
      translated: translated ?? this.translated,
      category: category ?? this.category,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'createdAt': createdAt.toIso8601String(),
        'from': from,
        'to': to,
        'original': original,
        'translated': translated,
        'category': noteCategoryToString(category),
      };

  factory HistoryItem.fromJson(Map<String, dynamic> json) => HistoryItem(
        id: json['id'] as String,
        createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ??
            DateTime.now(),
        from: (json['from'] ?? 'en') as String,
        to: (json['to'] ?? 'en') as String,
        original: (json['original'] ?? '') as String,
        translated: (json['translated'] ?? '') as String,
        category: noteCategoryFromString((json['category'] ?? 'ideas') as String),
      );
}
