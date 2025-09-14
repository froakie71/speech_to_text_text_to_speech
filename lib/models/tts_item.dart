class TtsItem {
  final String id;
  final DateTime createdAt;
  final String text;
  final String? language; // e.g. en-US
  final String? voiceName; // engine voice name if available
  final bool favorite;
  final String? audioPath; // local path to synthesized audio file, if any

  const TtsItem({
    required this.id,
    required this.createdAt,
    required this.text,
    this.language,
    this.voiceName,
    this.favorite = false,
    this.audioPath,
  });

  TtsItem copyWith({
    String? id,
    DateTime? createdAt,
    String? text,
    String? language,
    String? voiceName,
    bool? favorite,
    String? audioPath,
  }) {
    return TtsItem(
      id: id ?? this.id,
      createdAt: createdAt ?? this.createdAt,
      text: text ?? this.text,
      language: language ?? this.language,
      voiceName: voiceName ?? this.voiceName,
      favorite: favorite ?? this.favorite,
      audioPath: audioPath ?? this.audioPath,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'createdAt': createdAt.toIso8601String(),
        'text': text,
        'language': language,
        'voiceName': voiceName,
        'favorite': favorite,
        'audioPath': audioPath,
      };

  factory TtsItem.fromJson(Map<String, dynamic> json) => TtsItem(
        id: json['id'] as String,
        createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ?? DateTime.now(),
        text: (json['text'] ?? '') as String,
        language: json['language'] as String?,
        voiceName: json['voiceName'] as String?,
        favorite: (json['favorite'] ?? false) as bool,
        audioPath: json['audioPath'] as String?,
      );
}
