class CacheStats {
  const CacheStats({
    this.sizeBytes = 0,
    this.fileCount = 0,
    this.updatedAt,
    this.lastClearedAt,
    this.lastClearedBytes = 0,
  });

  final int sizeBytes;
  final int fileCount;
  final DateTime? updatedAt;
  final DateTime? lastClearedAt;
  final int lastClearedBytes;

  CacheStats copyWith({
    int? sizeBytes,
    int? fileCount,
    DateTime? updatedAt,
    DateTime? lastClearedAt,
    int? lastClearedBytes,
    bool clearUpdatedAt = false,
    bool clearLastClearedAt = false,
  }) {
    return CacheStats(
      sizeBytes: sizeBytes ?? this.sizeBytes,
      fileCount: fileCount ?? this.fileCount,
      updatedAt: clearUpdatedAt ? null : (updatedAt ?? this.updatedAt),
      lastClearedAt:
          clearLastClearedAt ? null : (lastClearedAt ?? this.lastClearedAt),
      lastClearedBytes: lastClearedBytes ?? this.lastClearedBytes,
    );
  }

  Map<String, dynamic> toJson() => {
        'sizeBytes': sizeBytes,
        'fileCount': fileCount,
        if (updatedAt != null) 'updatedAtMs': updatedAt!.millisecondsSinceEpoch,
        if (lastClearedAt != null)
          'lastClearedAtMs': lastClearedAt!.millisecondsSinceEpoch,
        'lastClearedBytes': lastClearedBytes,
      };

  factory CacheStats.fromJson(Map<String, dynamic> json) {
    final rawSize = (json['sizeBytes'] as num?)?.toInt() ?? 0;
    final rawCount = (json['fileCount'] as num?)?.toInt() ?? 0;
    final rawCleared = (json['lastClearedBytes'] as num?)?.toInt() ?? 0;
    final updatedMs = (json['updatedAtMs'] as num?)?.toInt();
    final clearedMs = (json['lastClearedAtMs'] as num?)?.toInt();
    return CacheStats(
      sizeBytes: rawSize < 0 ? 0 : rawSize,
      fileCount: rawCount < 0 ? 0 : rawCount,
      updatedAt: updatedMs != null && updatedMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(updatedMs)
          : null,
      lastClearedAt: clearedMs != null && clearedMs > 0
          ? DateTime.fromMillisecondsSinceEpoch(clearedMs)
          : null,
      lastClearedBytes: rawCleared < 0 ? 0 : rawCleared,
    );
  }
}
