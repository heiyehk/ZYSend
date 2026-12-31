import 'chat_message.dart';

const int kMaxMessageGroupNameLength = 24;

String? sanitizeMessageGroupName(String? raw) {
  if (raw == null) return null;
  final collapsed = raw.replaceAll(RegExp(r'[\r\n\t]+'), ' ').trim();
  if (collapsed.isEmpty) return null;
  final runes = collapsed.runes;
  final truncated = runes.length > kMaxMessageGroupNameLength
      ? String.fromCharCodes(runes.take(kMaxMessageGroupNameLength)).trim()
      : collapsed;
  return truncated.isEmpty ? null : truncated;
}

class MessageGroup {
  const MessageGroup({
    required this.id,
    required this.name,
    this.localName,
    required this.createdAt,
    required this.updatedAt,
  });

  final String id;
  final String name;
  final String? localName;
  final DateTime createdAt;
  final DateTime updatedAt;

  String get displayName =>
      (localName != null && localName!.trim().isNotEmpty)
          ? localName!.trim()
          : name;

  MessageGroup copyWith({
    String? name,
    String? localName,
    bool clearLocalName = false,
    DateTime? updatedAt,
  }) {
    return MessageGroup(
      id: id,
      name: name ?? this.name,
      localName: clearLocalName ? null : (localName ?? this.localName),
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        if (localName != null && localName!.trim().isNotEmpty)
          'localName': localName!.trim(),
        'createdAtMs': createdAt.millisecondsSinceEpoch,
        'updatedAtMs': updatedAt.millisecondsSinceEpoch,
      };

  factory MessageGroup.fromJson(Map<String, dynamic> json) {
    final id = ((json['id'] as String?) ?? '').trim();
    final name = sanitizeMessageGroupName(json['name'] as String?) ??
        (id.length > 8 ? id.substring(0, 8) : (id.isNotEmpty ? id : 'Group'));
    final localName = sanitizeMessageGroupName(json['localName'] as String?);
    final createdMs = (json['createdAtMs'] as num?)?.toInt() ?? 0;
    final updatedMs = (json['updatedAtMs'] as num?)?.toInt() ?? createdMs;
    return MessageGroup(
      id: id,
      name: name,
      localName: localName,
      createdAt: DateTime.fromMillisecondsSinceEpoch(createdMs),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedMs),
    );
  }
}

class MessageGroupSummary {
  const MessageGroupSummary({
    required this.group,
    required this.messageCount,
    this.latestMessage,
    required this.lastActivity,
  });

  final MessageGroup group;
  final int messageCount;
  final ChatMessage? latestMessage;
  final DateTime lastActivity;
}
