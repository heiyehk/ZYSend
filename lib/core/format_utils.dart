import 'dart:io';

import 'package:path/path.dart' as p;

String formatBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = bytes.toDouble();
  var unitIndex = 0;
  while (value >= 1024 && unitIndex < units.length - 1) {
    value /= 1024;
    unitIndex++;
  }
  final digits = unitIndex == 0 ? 0 : (value >= 100 ? 0 : 1);
  return '${value.toStringAsFixed(digits)} ${units[unitIndex]}';
}

String formatSpeed(double bytesPerSec) {
  if (bytesPerSec <= 1) return '';
  return '${formatBytes(bytesPerSec.round())}/s';
}

String formatTimeShort(DateTime time) {
  final h = time.hour.toString().padLeft(2, '0');
  final m = time.minute.toString().padLeft(2, '0');
  return '$h:$m';
}

String formatMessageTime(DateTime time, {DateTime? now}) {
  final ref = now ?? DateTime.now();
  final hhmm = formatTimeShort(time);
  if (time.year == ref.year &&
      time.month == ref.month &&
      time.day == ref.day) {
    return hhmm;
  }
  final mm = time.month.toString().padLeft(2, '0');
  final dd = time.day.toString().padLeft(2, '0');
  if (time.year == ref.year) {
    return '$mm-$dd $hhmm';
  }
  return '${time.year}-$mm-$dd $hhmm';
}

const _imageExtensions = <String>{
  '.jpg',
  '.jpeg',
  '.png',
  '.gif',
  '.webp',
  '.bmp',
  '.heic',
  '.heif',
};

bool isImageFileName(String name) {
  final ext = p.extension(name).toLowerCase();
  return _imageExtensions.contains(ext);
}

enum FileVisualKind {
  image,
  video,
  audio,
  apk,
  pdf,
  archive,
  document,
  code,
  installer,
  generic,
}

FileVisualKind classifyFileKind(String? fileName, String? mimeType) {
  final ext = p.extension(fileName ?? '').toLowerCase();
  final mime = (mimeType ?? '').toLowerCase();
  if (_imageExtensions.contains(ext) ||
      ext == '.svg' ||
      mime.startsWith('image/')) {
    return FileVisualKind.image;
  }
  if (const {'.mp4', '.mkv', '.mov', '.avi', '.webm', '.flv'}.contains(ext) ||
      mime.startsWith('video/')) {
    return FileVisualKind.video;
  }
  if (const {'.mp3', '.wav', '.flac', '.aac', '.ogg', '.m4a'}.contains(ext) ||
      mime.startsWith('audio/')) {
    return FileVisualKind.audio;
  }
  if (ext == '.apk' || mime == 'application/vnd.android.package-archive') {
    return FileVisualKind.apk;
  }
  if (ext == '.pdf' || mime == 'application/pdf') {
    return FileVisualKind.pdf;
  }
  if (const {'.zip', '.7z', '.rar', '.tar', '.gz', '.xz'}.contains(ext)) {
    return FileVisualKind.archive;
  }
  if (const {'.exe', '.msi', '.dmg', '.deb', '.rpm', '.appimage'}
      .contains(ext)) {
    return FileVisualKind.installer;
  }
  if (const {'.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.txt', '.md', '.csv'}
      .contains(ext)) {
    return FileVisualKind.document;
  }
  if (const {
    '.json',
    '.yaml',
    '.yml',
    '.xml',
    '.dart',
    '.py',
    '.js',
    '.ts',
    '.kt',
    '.swift',
    '.cpp',
    '.h',
    '.log',
  }.contains(ext)) {
    return FileVisualKind.code;
  }
  return FileVisualKind.generic;
}

String guessMimeType(String fileName) {
  return switch (p.extension(fileName).toLowerCase()) {
    '.jpg' || '.jpeg' => 'image/jpeg',
    '.png' => 'image/png',
    '.gif' => 'image/gif',
    '.webp' => 'image/webp',
    '.bmp' => 'image/bmp',
    '.heic' => 'image/heic',
    '.heif' => 'image/heif',
    '.svg' => 'image/svg+xml',
    '.pdf' => 'application/pdf',
    '.txt' || '.log' || '.md' => 'text/plain',
    '.csv' => 'text/csv',
    '.json' => 'application/json',
    '.xml' => 'application/xml',
    '.yaml' || '.yml' => 'application/x-yaml',
    '.dart' || '.py' || '.js' || '.ts' => 'text/plain',
    '.zip' => 'application/zip',
    '.7z' => 'application/x-7z-compressed',
    '.rar' => 'application/vnd.rar',
    '.tar' => 'application/x-tar',
    '.gz' => 'application/gzip',
    '.xz' => 'application/x-xz',
    '.mp4' => 'video/mp4',
    '.mkv' => 'video/x-matroska',
    '.mov' => 'video/quicktime',
    '.avi' => 'video/x-msvideo',
    '.webm' => 'video/webm',
    '.flv' => 'video/x-flv',
    '.mp3' => 'audio/mpeg',
    '.wav' => 'audio/wav',
    '.flac' => 'audio/flac',
    '.aac' => 'audio/aac',
    '.ogg' => 'audio/ogg',
    '.m4a' => 'audio/mp4',
    '.apk' => 'application/vnd.android.package-archive',
    '.exe' || '.msi' => 'application/octet-stream',
    '.dmg' => 'application/x-apple-diskimage',
    '.deb' => 'application/vnd.debian.binary-package',
    '.doc' => 'application/msword',
    '.docx' =>
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    '.xls' => 'application/vnd.ms-excel',
    '.xlsx' =>
      'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    '.ppt' => 'application/vnd.ms-powerpoint',
    '.pptx' =>
      'application/vnd.openxmlformats-officedocument.presentationml.presentation',
    _ => 'application/octet-stream',
  };
}

final _urlRegex = RegExp(
  r'https?://[^\s<>"\x27，。！？；：、（）【】《》]+',
  caseSensitive: false,
);

List<String> extractUrls(String text) {
  if (!text.contains('://')) return const <String>[];
  final seen = <String>{};
  final urls = <String>[];
  for (final match in _urlRegex.allMatches(text)) {
    var url = match.group(0)!;
    while (url.endsWith('.') ||
        url.endsWith(',') ||
        url.endsWith(')') ||
        url.endsWith(']')) {
      url = url.substring(0, url.length - 1);
    }
    if (seen.add(url)) {
      urls.add(url);
    }
  }
  return urls;
}

String sanitizeFileName(String raw) {
  var cleaned = raw.replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1f]'), '_').trim();
  if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') {
    cleaned = 'file_${DateTime.now().millisecondsSinceEpoch}';
  }
  return cleaned;
}

String sanitizeIdForFile(String raw) {
  final cleaned = raw.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
  return cleaned.isEmpty ? 'peer' : cleaned;
}

Future<File> uniqueFilePath(Directory dir, String fileName) async {
  await dir.create(recursive: true);
  final safeName = sanitizeFileName(fileName);
  var candidate = File(p.join(dir.path, safeName));
  if (!await candidate.exists()) return candidate;
  final stem = p.basenameWithoutExtension(safeName);
  final ext = p.extension(safeName);
  var index = 1;
  while (await candidate.exists()) {
    candidate = File(p.join(dir.path, '$stem ($index)$ext'));
    index++;
  }
  return candidate;
}
