part of '../main.dart';

class Track {
  Track({
    required this.name,
    required this.uri,
    required this.localPath,
    required this.folder,
    this.durationMs = 0,
  });

  final String name;
  final String uri;
  String localPath;
  final String folder;
  int durationMs;

  String get duration {
    final seconds = durationMs ~/ 1000;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'uri': uri,
        'localPath': localPath,
        'folder': folder,
        'durationMs': durationMs,
      };

  factory Track.fromJson(Map<String, dynamic> json) => Track(
        name: json['name'] as String,
        uri: json['uri'] as String,
        localPath: json['localPath'] as String,
        folder: (json['folder'] as String?) ?? '',
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
      );
}
