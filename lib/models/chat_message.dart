import 'message_group.dart';

enum MessageDirection {
  outgoing,
  incoming;

  static MessageDirection fromName(String? value) {
    return value == 'incoming'
        ? MessageDirection.incoming
        : MessageDirection.outgoing;
  }
}

enum MessageType {
  text,
  file,
  image;

  static MessageType fromName(String? value) {
    for (final item in MessageType.values) {
      if (item.name == value) return item;
    }
    return MessageType.text;
  }
}

enum MessageStatus {
  sending,
  waitingOnline,
  delivered,
  failed,
  pendingAccept,
  transferring,
  completed,
  rejected,
  cancelled,
  recalled;

  static MessageStatus fromName(String? value) {
    for (final item in MessageStatus.values) {
      if (item.name == value) return item;
    }
    return MessageStatus.failed;
  }

  bool get isActiveTransfer => this == MessageStatus.transferring;
}

class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.peerId,
    required this.direction,
    required this.type,
    required this.timestamp,
    required this.status,
    this.text,
    this.transferId,
    this.fileName,
    this.fileSize,
    this.mimeType,
    this.localPath,
    this.contentUri,
    this.displayPath,
    this.transferredBytes = 0,
    this.speedBytesPerSec = 0,
    this.downloadToken,
    this.errorMessage,
    this.groupId,
    this.groupName,
  });

  final String id;
  final String peerId;
  final MessageDirection direction;
  final MessageType type;
  final DateTime timestamp;
  final MessageStatus status;
  final String? text;
  final String? transferId;
  final String? fileName;
  final int? fileSize;
  final String? mimeType;
  final String? localPath;
  final String? contentUri;
  final String? displayPath;
  final int transferredBytes;
  final double speedBytesPerSec;
  final String? downloadToken;
  final String? errorMessage;
  final String? groupId;
  final String? groupName;

  static const Duration recallWindow = Duration(minutes: 5);

  bool get isOutgoing => direction == MessageDirection.outgoing;
  bool get isFileLike => type == MessageType.file || type == MessageType.image;
  bool get isRecalled => status == MessageStatus.recalled;
  bool get hasGroup => groupId != null && groupId!.isNotEmpty;

  /// Returns true if an outgoing message can still be recalled at [now].
  bool canRecallAt(DateTime now) {
    if (!isOutgoing) return false;
    final recallable = status == MessageStatus.delivered ||
        status == MessageStatus.pendingAccept ||
        status == MessageStatus.transferring ||
        status == MessageStatus.completed;
    if (!recallable) return false;
    return now.difference(timestamp) <= recallWindow;
  }

  double get progress {
    final total = fileSize ?? 0;
    if (total <= 0) {
      return status == MessageStatus.completed ? 1.0 : 0.0;
    }
    return (transferredBytes / total).clamp(0.0, 1.0);
  }

  ChatMessage copyWith({
    String? id,
    String? peerId,
    MessageDirection? direction,
    MessageType? type,
    DateTime? timestamp,
    MessageStatus? status,
    String? text,
    String? transferId,
    String? fileName,
    int? fileSize,
    String? mimeType,
    String? localPath,
    String? contentUri,
    String? displayPath,
    int? transferredBytes,
    double? speedBytesPerSec,
    String? downloadToken,
    String? errorMessage,
    String? groupId,
    String? groupName,
    bool clearError = false,
    bool clearText = false,
    bool clearFilePaths = false,
    bool clearLocalPath = false,
  }) {
    return ChatMessage(
      id: id ?? this.id,
      peerId: peerId ?? this.peerId,
      direction: direction ?? this.direction,
      type: type ?? this.type,
      timestamp: timestamp ?? this.timestamp,
      status: status ?? this.status,
      text: clearText ? null : (text ?? this.text),
      transferId: transferId ?? this.transferId,
      fileName: fileName ?? this.fileName,
      fileSize: fileSize ?? this.fileSize,
      mimeType: mimeType ?? this.mimeType,
      localPath: (clearFilePaths || clearLocalPath)
          ? null
          : (localPath ?? this.localPath),
      contentUri: clearFilePaths ? null : (contentUri ?? this.contentUri),
      displayPath: clearFilePaths ? null : (displayPath ?? this.displayPath),
      transferredBytes: transferredBytes ?? this.transferredBytes,
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      downloadToken: downloadToken ?? this.downloadToken,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      groupId: groupId ?? this.groupId,
      groupName: groupName ?? this.groupName,
    );
  }

  String toPreviewText() {
    if (isRecalled) return '[已撤回]';
    if (type == MessageType.text) {
      return (text ?? '').replaceAll(RegExp(r'\s+'), ' ').trim();
    }
    final name = fileName ?? 'file';
    return type == MessageType.image ? '[Image] $name' : '[File] $name';
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'peerId': peerId,
        'direction': direction.name,
        'type': type.name,
        'timestampMs': timestamp.millisecondsSinceEpoch,
        'status': status.name,
        'text': text,
        'transferId': transferId,
        'fileName': fileName,
        'fileSize': fileSize,
        'mimeType': mimeType,
        'localPath': localPath,
        'contentUri': contentUri,
        'displayPath': displayPath,
        'transferredBytes': transferredBytes,
        'errorMessage': errorMessage,
        if (groupId != null && groupId!.isNotEmpty) 'groupId': groupId,
        if (groupName != null && groupName!.isNotEmpty) 'groupName': groupName,
      };

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final tsMs = (json['timestampMs'] as num?)?.toInt() ?? 0;
    var status = MessageStatus.fromName(json['status'] as String?);
    // Avoid stuck spinners or unexpected auto-sends after app restart.
    if (status == MessageStatus.transferring ||
        status == MessageStatus.sending ||
        status == MessageStatus.waitingOnline) {
      status = MessageStatus.cancelled;
    } else if (status == MessageStatus.pendingAccept) {
      status = MessageStatus.cancelled;
    }
    final rawGroupId = (json['groupId'] as String?)?.trim();
    final groupId =
        (rawGroupId != null && rawGroupId.isNotEmpty) ? rawGroupId : null;
    final groupName = groupId == null
        ? null
        : sanitizeMessageGroupName(json['groupName'] as String?);
    return ChatMessage(
      id: (json['id'] as String?) ?? '',
      peerId: (json['peerId'] as String?) ?? '',
      direction: MessageDirection.fromName(json['direction'] as String?),
      type: MessageType.fromName(json['type'] as String?),
      timestamp: DateTime.fromMillisecondsSinceEpoch(tsMs),
      status: status,
      text: json['text'] as String?,
      transferId: json['transferId'] as String?,
      fileName: json['fileName'] as String?,
      fileSize: (json['fileSize'] as num?)?.toInt(),
      mimeType: json['mimeType'] as String?,
      localPath: json['localPath'] as String?,
      contentUri: json['contentUri'] as String?,
      displayPath: json['displayPath'] as String?,
      transferredBytes: (json['transferredBytes'] as num?)?.toInt() ?? 0,
      errorMessage: json['errorMessage'] as String?,
      groupId: groupId,
      groupName: groupName,
    );
  }
}
