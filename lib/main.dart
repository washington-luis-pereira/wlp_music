import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:just_audio/just_audio.dart';
import 'package:path_provider/path_provider.dart';
import 'package:saf/saf.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

void main() => runApp(const WlpMusicApp());

const Color lime = Color(0xFF9CFF38);
const Color frame = Color(0xFF555568);
const Color blueSelect = Color(0xFF071CDB);

const _audioExtensions = {
  'mp3',
  'wav',
  'flac',
  'aac',
  'm4a',
  'ogg',
  'wma',
  'opus',
  'amr',
  'aiff',
  'aif',
  'ape',
  '3gp',
  'mp4',
};

class WlpMusicApp extends StatelessWidget {
  const WlpMusicApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'WLP Music',
        debugShowCheckedModeBanner: false,
        theme: ThemeData.dark().copyWith(
          scaffoldBackgroundColor: const Color(0xFF171722),
          splashColor: lime.withValues(alpha: .12),
          highlightColor: lime.withValues(alpha: .08),
        ),
        home: const PlayerScreen(),
      );
}

class _FolderLegendItem extends StatelessWidget {
  const _FolderLegendItem({
    required this.color,
    required this.icon,
    required this.label,
  });

  final Color color;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(label, style: const TextStyle(fontSize: 10)),
        ],
      );
}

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
    final minutes = seconds ~/ 60;
    return '$minutes:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  String get extension {
    final parts = name.toLowerCase().split('.');
    return parts.length > 1 ? parts.last : '';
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

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});
  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  final Saf _saf = Saf();
  final AndroidEqualizer _equalizer = AndroidEqualizer();
  late final AudioPlayer _audio = AudioPlayer(
    audioPipeline: AudioPipeline(androidAudioEffects: [_equalizer]),
  );
  final ScrollController _playlistScrollController = ScrollController();
  final List<Track> _tracks = [];
  final List<int> _priority = [];
  final Map<String, List<Track>> _savedPlaylists = {};

  int _selected = -1;
  int _playing = -1;
  bool _shuffle = false;
  bool _busy = false;
  double _volume = .8;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  StreamSubscription<PlayerState>? _playerStateSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration?>? _durationSub;
  Directory? _musicDir;
  SharedPreferences? _prefs;
  List<AndroidEqualizerBand> _eqBands = [];
  double _eqMinDb = -15;
  double _eqMaxDb = 15;
  bool _eqSavedEnabled = false;
  List<double> _eqSavedGains = [];
  String _eqPresetName = 'Normal';
  bool _eqSettingsApplied = false;
  int _lastPersistedSecond = -1;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialize();
    _playerStateSub = _audio.playerStateStream.listen((state) {
      if (!mounted) return;
      if (state.processingState == ProcessingState.completed) {
        _advanceAfterCompletion();
      }
      setState(() {});
      unawaited(_prefs == null ? Future<void>.value() : _persistPlayerState());
    });
    _positionSub = _audio.positionStream.listen((value) {
      if (mounted) {
        setState(() => _position = value);
        if (value.inSeconds % 5 == 0 &&
            value.inSeconds != _lastPersistedSecond) {
          _lastPersistedSecond = value.inSeconds;
          unawaited(_persistPlayerState());
        }
      }
    });
    _durationSub = _audio.durationStream.listen((value) {
      if (mounted) setState(() => _duration = value ?? Duration.zero);
    });
  }

  Future<void> _initialize() async {
    _prefs = await SharedPreferences.getInstance();
    _musicDir = await getApplicationSupportDirectory();
    _eqSavedEnabled = _prefs!.getBool('wlp_eq_enabled') ?? false;
    _eqPresetName = _prefs!.getString('wlp_eq_preset') ?? 'Normal';
    final savedEq = _prefs!.getString('wlp_eq_gains');
    if (savedEq != null) {
      try {
        _eqSavedGains = (jsonDecode(savedEq) as List)
            .map((value) => (value as num).toDouble())
            .toList();
      } catch (_) {
        _eqSavedGains = [];
      }
    }
    final saved = _prefs!.getString('wlp_last_playlist');
    final playlists = _prefs!.getString('wlp_saved_playlists');
    if (playlists != null) {
      try {
        final decoded = jsonDecode(playlists) as Map<String, dynamic>;
        decoded.forEach((name, value) {
          _savedPlaylists[name] = (value as List)
              .map((e) => Track.fromJson(Map<String, dynamic>.from(e)))
              .toList();
        });
      } catch (_) {
        _savedPlaylists.clear();
      }
    }
    if (saved != null) {
      try {
        final decoded = (jsonDecode(saved) as List)
            .map((e) => Track.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        for (final track in decoded) {
          if (await _ensureLocalFile(track)) _tracks.add(track);
        }
      } catch (_) {
        _tracks.clear();
      }
    }
    _volume =
        (_prefs!.getDouble('wlp_volume') ?? .8).clamp(0.0, 1.0).toDouble();
    _shuffle = _prefs!.getBool('wlp_shuffle') ?? false;
    _selected = _prefs!.getInt('wlp_selected') ?? -1;
    // A inicialização restaura a playlist e as preferências, mas sempre abre parada.
    _playing = -1;
    final savedPriority = _prefs!.getString('wlp_priority');
    if (savedPriority != null) {
      try {
        _priority
          ..clear()
          ..addAll(
            (jsonDecode(savedPriority) as List)
                .map((e) => (e as num).toInt())
                .where((i) => i >= 0 && i < _tracks.length),
          );
      } catch (_) {}
    }
    _selected =
        _tracks.isEmpty ? -1 : _selected.clamp(-1, _tracks.length - 1).toInt();
    _playing =
        _tracks.isEmpty ? -1 : _playing.clamp(-1, _tracks.length - 1).toInt();
    _position = Duration.zero;
    _duration = Duration.zero;
    // Não carregar a última faixa nem restaurar sua posição ao reabrir o app.
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      unawaited(_persistPlayerState());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_persistPlayerState());
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _playlistScrollController.dispose();
    _audio.dispose();
    super.dispose();
  }

  String _documentIdentity(String value) {
    try {
      final uri = Uri.parse(value);
      final segments = uri.pathSegments;
      final documentIndex = segments.lastIndexOf('document');
      if (documentIndex >= 0 && documentIndex + 1 < segments.length) {
        return Uri.decodeComponent(segments[documentIndex + 1]).toLowerCase();
      }
      return Uri.decodeComponent(segments.isEmpty ? value : segments.last)
          .toLowerCase();
    } catch (_) {
      return value.trim().toLowerCase();
    }
  }

  bool _alreadyImported(String uri, String name) {
    final identity = _documentIdentity(uri);
    return _tracks.any((track) {
      if (track.uri == uri || _documentIdentity(track.uri) == identity) {
        return true;
      }
      // Alguns provedores SAF devolvem URIs diferentes para o mesmo arquivo
      // ao selecionar o arquivo individualmente e ao percorrer a pasta.
      // Evita duplicar a mesma faixa mesmo quando o seletor SAF devolve
      // uma URI diferente. A comparação do nome é insensível a maiúsculas.
      return track.name.trim().toLowerCase() == name.trim().toLowerCase();
    });
  }

  bool _isAudioName(String name) {
    final parts = name.toLowerCase().split('.');
    return parts.length > 1 && _audioExtensions.contains(parts.last);
  }

  String _normalizeFolderPath(String value) {
    var path = value.trim().replaceAll('\\\\', '/');
    path = path.replaceAll(RegExp(r'/+'), '/');
    while (path.startsWith('/')) {
      path = path.substring(1);
    }
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    return path;
  }

  String _folderPathForTrack(Track track) {
    var path = _normalizeFolderPath(track.folder);
    final trackName = track.name.trim();
    final suffix = '/$trackName';
    if (path.toLowerCase().endsWith(suffix.toLowerCase())) {
      path = path.substring(0, path.length - suffix.length);
    } else if (path.toLowerCase() == trackName.toLowerCase()) {
      path = '';
    }
    return _normalizeFolderPath(path);
  }

  Future<bool> _ensureLocalFile(Track track) async {
    final file = File(track.localPath);
    if (await file.exists()) return true;
    if (track.uri.isEmpty || _musicDir == null) return false;
    try {
      final safeName =
          '${DateTime.now().microsecondsSinceEpoch}_${track.name.replaceAll(RegExp(r'[\\\\/:*?"<>|]'), '_')}';
      final target = '${_musicDir!.path}${Platform.pathSeparator}$safeName';
      await _saf.copyToLocalFile(track.uri, target);
      track.localPath = target;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Track?> _importDocument(
    SafDocumentFile document, {
    String folder = '',
  }) async {
    if (document.isDir || !_isAudioName(document.name)) return null;
    if (_alreadyImported(document.uri, document.name)) return null;
    final targetName =
        '${DateTime.now().microsecondsSinceEpoch}_${document.name.replaceAll(RegExp(r'[\\\\/:*?"<>|]'), '_')}';
    final target = '${_musicDir!.path}${Platform.pathSeparator}$targetName';
    await _saf.copyToLocalFile(document.uri, target);
    final track = Track(
      name: document.name,
      uri: document.uri,
      localPath: target,
      folder: folder,
    );
    try {
      final duration = await _audio.setFilePath(target);
      track.durationMs = duration?.inMilliseconds ?? 0;
      await _audio.stop();
    } catch (_) {
      // A extensão pode existir sem que o decodificador Android consiga lê-la.
      // Mantemos o arquivo na playlist e o erro será informado ao tentar tocar.
    }
    return track;
  }

  Future<void> _runBusy(Future<void> Function() operation) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await operation();
    } catch (error) {
      _snack('Não foi possível concluir: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 3)),
    );
  }

  Future<void> _persistLastPlaylist() async {
    await _prefs?.setString(
      'wlp_last_playlist',
      jsonEncode(_tracks.map((track) => track.toJson()).toList()),
    );
  }

  Future<void> _persistPlayerState() async {
    if (_prefs == null) return;
    await _persistLastPlaylist();
    await _prefs!.setDouble('wlp_volume', _volume);
    await _prefs!.setBool('wlp_shuffle', _shuffle);
    await _prefs!.setInt('wlp_selected', _selected);
    await _prefs!.setInt('wlp_playing', _playing);
    await _prefs!.setString('wlp_priority', jsonEncode(_priority));
    await _prefs!.setInt('wlp_position_ms', 0);
    await _prefs!.setBool('wlp_was_playing', false);
    if (_eqSettingsApplied || _eqBands.isNotEmpty) {
      await _persistEqualizerSettings();
    }
  }

  Future<void> _addMusic() => _runBusy(() async {
        final document = await _saf.pickFile(
          mimeTypes: const ['audio/*'],
          persistablePermission: true,
        );
        if (document == null) return;
        if (!_isAudioName(document.name)) {
          _snack('Formato de áudio não reconhecido.');
          return;
        }
        if (_alreadyImported(document.uri, document.name)) {
          _snack('Essa música já está na playlist.');
          return;
        }
        final track = await _importDocument(document);
        if (track != null) {
          setState(() {
            _tracks.add(track);
            _selected = _tracks.length - 1;
          });
          await _persistPlayerState();
          _snack('Música adicionada: ${track.name}');
        }
      });

  Future<void> _addFolder() => _runBusy(() async {
        final directory = await _saf.pickDirectory();
        if (directory == null) return;
        var added = 0;
        var duplicates = 0;
        // O SAF pode devolver relativePath sem incluir a pasta selecionada.
        // Guardamos o nome da raiz para que músicas diretamente nela também
        // sejam associadas à pasta correta.
        final rootFolder = _normalizeFolderPath(directory.name);
        await for (final entry in _saf.walk(directory.uri)) {
          final file = entry.file;
          if (file.isDir || !_isAudioName(file.name)) continue;
          if (_alreadyImported(file.uri, file.name)) {
            duplicates++;
            continue;
          }
          var relativeFolder = entry.relativePath.trim().replaceAll('\\', '/');
          final fileSuffix = '/${file.name}';
          if (relativeFolder.toLowerCase().endsWith(fileSuffix.toLowerCase())) {
            relativeFolder = relativeFolder.substring(
              0,
              relativeFolder.length - fileSuffix.length,
            );
          } else if (relativeFolder.toLowerCase() == file.name.toLowerCase()) {
            relativeFolder = '';
          }
          relativeFolder = _normalizeFolderPath(relativeFolder);
          if (rootFolder.isNotEmpty &&
              relativeFolder.toLowerCase() != rootFolder.toLowerCase() &&
              !relativeFolder
                  .toLowerCase()
                  .startsWith('${rootFolder.toLowerCase()}/')) {
            relativeFolder = relativeFolder.isEmpty
                ? rootFolder
                : '$rootFolder/$relativeFolder';
          }
          final track = await _importDocument(file, folder: relativeFolder);
          if (track != null) {
            _tracks.add(track);
            added++;
            if (mounted) setState(() {});
          }
        }
        if (_tracks.isNotEmpty) _selected = _selected < 0 ? 0 : _selected;
        await _persistPlayerState();
        _snack(
          '$added música(s) adicionada(s); $duplicates duplicada(s) ignorada(s).',
        );
      });

  Future<void> _applySavedEqualizerSettings() async {
    try {
      final parameters = await _equalizer.parameters;
      _eqBands = parameters.bands;
      _eqMinDb = parameters.minDecibels;
      _eqMaxDb = parameters.maxDecibels;
      for (var i = 0; i < _eqBands.length && i < _eqSavedGains.length; i++) {
        await _eqBands[i].setGain(
          _eqSavedGains[i].clamp(_eqMinDb, _eqMaxDb).toDouble(),
        );
      }
      await _equalizer.setEnabled(_eqSavedEnabled);
      _eqSettingsApplied = true;
    } catch (_) {
      // Alguns dispositivos disponibilizam o equalizador após a sessão de áudio.
    }
  }

  Future<void> _playIndex(int index) async {
    if (index < 0 || index >= _tracks.length) return;
    await _runBusy(() async {
      final track = _tracks[index];
      if (!await _ensureLocalFile(track)) {
        _snack(
          'Não foi possível acessar ${track.name}. Adicione a música novamente.',
        );
        return;
      }
      try {
        await _audio.setFilePath(track.localPath);
        await _applySavedEqualizerSettings();
        await _audio.setVolume(_volume);
        setState(() {
          _playing = index;
          _selected = index;
          _position = Duration.zero;
          _duration = _audio.duration ?? Duration.zero;
        });
        _scrollPlaylistTo(index);
        unawaited(_audio.play());
        await _persistPlayerState();
      } catch (error) {
        _snack('Erro ao reproduzir ${track.name}: $error');
      }
    });
  }

  void _scrollPlaylistTo(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_playlistScrollController.hasClients) return;
      const rowExtent = 22.0;
      final target = (index * rowExtent).clamp(
        0.0,
        _playlistScrollController.position.maxScrollExtent,
      );
      _playlistScrollController.animateTo(
        target,
        duration: const Duration(milliseconds: 280),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _playPause() async {
    if (_tracks.isEmpty) {
      _snack('Adicione músicas à playlist primeiro.');
      return;
    }
    if (_audio.playing) {
      // Se outra faixa foi selecionada manualmente, o próximo Play troca para ela.
      if (_selected >= 0 && _selected != _playing) {
        await _playIndex(_selected);
      } else {
        await _audio.pause();
        await _persistPlayerState();
      }
      return;
    }
    if (_selected >= 0 && _selected != _playing) {
      await _playIndex(_selected);
      return;
    }
    if (_playing >= 0 && _audio.processingState != ProcessingState.idle) {
      unawaited(_audio.play());
      await _persistPlayerState();
      return;
    }
    final index = _priority.isNotEmpty
        ? _priority.removeAt(0)
        : (_selected >= 0 ? _selected : 0);
    await _playIndex(index);
  }

  Future<void> _next() async {
    if (_tracks.isEmpty) return;
    int next;
    if (_priority.isNotEmpty) {
      next = _priority.removeAt(0);
    } else if (_shuffle) {
      final candidates = List<int>.generate(_tracks.length, (i) => i)
        ..remove(_playing);
      candidates.shuffle();
      next = candidates.first;
    } else {
      next = (_playing + 1) % _tracks.length;
    }
    await _playIndex(next);
  }

  Future<void> _previous() async {
    if (_tracks.isEmpty) return;
    if (_position.inSeconds > 3) {
      await _audio.seek(Duration.zero);
      return;
    }
    final previous = _playing <= 0 ? _tracks.length - 1 : _playing - 1;
    await _playIndex(previous);
  }

  Future<void> _advanceAfterCompletion() async {
    if (!mounted || _tracks.isEmpty) return;
    await _next();
  }

  Future<void> _stop() async {
    await _audio.stop();
    if (mounted) {
      setState(() {
        _playing = -1;
        _position = Duration.zero;
      });
    }
    await _persistPlayerState();
  }

  Future<void> _removeSelected() async {
    final folders = <String>{};
    for (final track in _tracks) {
      final path = _folderPathForTrack(track);
      if (path.isEmpty || path == '.') continue;
      final parts = path.split('/')..removeWhere((e) => e.isEmpty || e == '.');
      var current = '';
      for (final part in parts) {
        current = current.isEmpty ? part : '$current/$part';
        folders.add(current);
      }
    }
    var action =
        _selected >= 0 && _selected < _tracks.length ? 'music' : 'folder';
    String? folder = folders.isEmpty ? null : (folders.toList()..sort()).first;
    var recursive = false;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          backgroundColor: const Color(0xFF252536),
          title: const Text('REMOVER CONTEÚDO'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              RadioGroup<String>(
                groupValue: action,
                onChanged: (value) {
                  if (value == 'music' &&
                      _selected >= 0 &&
                      _selected < _tracks.length) {
                    refresh(() => action = value!);
                  } else if (value == 'folder' && folders.isNotEmpty) {
                    refresh(() => action = value!);
                  }
                },
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_selected >= 0 && _selected < _tracks.length)
                      RadioListTile<String>(
                        value: 'music',
                        title: const Text('Remover música selecionada'),
                        subtitle: Text(_tracks[_selected].name),
                      ),
                    if (folders.isNotEmpty)
                      const RadioListTile<String>(
                        value: 'folder',
                        title: Text('Remover uma pasta'),
                      ),
                  ],
                ),
              ),
              if (action == 'folder' && folders.isNotEmpty) ...[
                DropdownButton<String>(
                  isExpanded: true,
                  value: folder,
                  dropdownColor: const Color(0xFF30313E),
                  items: (folders.toList()..sort()).map((f) {
                    final normalizedFolder =
                        _normalizeFolderPath(f).toLowerCase();
                    final directCount = _tracks
                        .where(
                          (track) =>
                              _folderPathForTrack(track).toLowerCase() ==
                              normalizedFolder,
                        )
                        .length;
                    final nestedCount = _tracks
                        .where(
                          (track) => _folderPathForTrack(track)
                              .toLowerCase()
                              .startsWith('$normalizedFolder/'),
                        )
                        .length;
                    final Color markerColor = directCount > 0
                        ? lime
                        : nestedCount > 0
                            ? const Color(0xFF55B7FF)
                            : Colors.grey;
                    final marker = directCount > 0
                        ? Icons.music_note
                        : nestedCount > 0
                            ? Icons.library_music
                            : Icons.remove;
                    final depth = f.split('/').length - 1;
                    return DropdownMenuItem<String>(
                      value: f,
                      child: Row(
                        children: [
                          SizedBox(width: depth * 14.0),
                          Icon(marker, size: 16, color: markerColor),
                          const SizedBox(width: 7),
                          Expanded(
                            child: Text(
                              f.split('/').last,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                  onChanged: (v) => refresh(() => folder = v),
                ),
                const Padding(
                  padding: EdgeInsets.only(top: 4, bottom: 8),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 4,
                    children: [
                      _FolderLegendItem(
                        color: lime,
                        icon: Icons.music_note,
                        label: 'Músicas na pasta',
                      ),
                      _FolderLegendItem(
                        color: Color(0xFF55B7FF),
                        icon: Icons.library_music,
                        label: 'Músicas nas subpastas',
                      ),
                      _FolderLegendItem(
                        color: Colors.grey,
                        icon: Icons.remove,
                        label: 'Sem músicas',
                      ),
                    ],
                  ),
                ),
                CheckboxListTile(
                  value: recursive,
                  contentPadding: EdgeInsets.zero,
                  onChanged: (v) => refresh(() => recursive = v ?? false),
                  title: const Text('Remover também as subpastas'),
                  subtitle: const Text(
                    'Desmarcado: somente músicas diretamente nesta pasta.',
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('CANCELAR'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, action),
              child: const Text('CONTINUAR'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'music') {
      if (_selected < 0 || _selected >= _tracks.length) return;
      final name = _tracks[_selected].name;
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF252536),
          title: const Text('Confirmar remoção'),
          content: Text('Deseja remover "$name" da playlist?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('CANCELAR'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('REMOVER'),
            ),
          ],
        ),
      );
      if (ok == true) await _removeTrackIndices({_selected});
      return;
    }
    if (folder == null) return;
    final direct = <int>{};
    final nested = <int>{};
    final normalizedFolder = _normalizeFolderPath(folder ?? '').toLowerCase();
    for (var i = 0; i < _tracks.length; i++) {
      final path = _folderPathForTrack(_tracks[i]).toLowerCase();
      if (path == normalizedFolder) direct.add(i);
      if (path.startsWith('$normalizedFolder/')) nested.add(i);
    }
    if (!recursive && direct.isEmpty) {
      _snack(
        'Não há músicas diretamente nesta pasta. As músicas das subpastas não foram apagadas.',
      );
      return;
    }
    final removals = recursive ? {...direct, ...nested} : direct;
    if (removals.isEmpty) {
      _snack('Não há músicas para remover nesta pasta.');
      return;
    }
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF252536),
        title: const Text('Confirmar remoção da pasta'),
        content: Text(
          recursive
              ? 'Remover ${removals.length} música(s) de "$folder" e de todas as subpastas?'
              : 'Remover ${removals.length} música(s) diretamente de "$folder"? As subpastas serão preservadas.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('CANCELAR'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('REMOVER'),
          ),
        ],
      ),
    );
    if (ok == true) await _removeTrackIndices(removals);
  }

  Future<void> _removeTrackIndices(Set<int> indices) async {
    if (indices.contains(_playing)) await _stop();
    final ordered = indices.toList()..sort();
    setState(() {
      for (final i in ordered.reversed) {
        if (i >= 0 && i < _tracks.length) _tracks.removeAt(i);
      }
      int remap(int i) => i < 0 || indices.contains(i)
          ? -1
          : i - ordered.where((r) => r < i).length;
      _selected = remap(_selected);
      _playing = remap(_playing);
      for (var i = _priority.length - 1; i >= 0; i--) {
        final old = _priority[i];
        if (indices.contains(old)) {
          _priority.removeAt(i);
        } else {
          _priority[i] = old - ordered.where((r) => r < old).length;
        }
      }
      if (_tracks.isNotEmpty && _selected < 0) _selected = 0;
    });
    await _persistPlayerState();
  }

  Future<void> _clearPlaylist() async {
    if (_tracks.isEmpty) {
      _snack('A playlist já está vazia.');
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF252536),
        title: const Text('Limpar playlist?'),
        content: const Text(
          'Todas as músicas serão removidas da playlist atual.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('CANCELAR'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('LIMPAR'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _stop();
    setState(() {
      _tracks.clear();
      _priority.clear();
      _selected = -1;
      _playing = -1;
    });
    await _persistPlayerState();
  }

  Future<void> _savePlaylist() async {
    if (_tracks.isEmpty) {
      _snack('A playlist está vazia. Nada foi salvo.');
      return;
    }
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF252536),
        title: const Text('Salvar playlist'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Nome da playlist'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('CANCELAR'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('SALVAR'),
          ),
        ],
      ),
    );
    if (name == null) return;
    if (name.isEmpty) {
      _snack('Digite um nome para a playlist.');
      return;
    }
    _savedPlaylists[name] =
        _tracks.map((t) => Track.fromJson(t.toJson())).toList();
    await _prefs?.setString(
      'wlp_saved_playlists',
      jsonEncode(
        _savedPlaylists.map(
          (key, value) => MapEntry(key, value.map((t) => t.toJson()).toList()),
        ),
      ),
    );
    _snack('Playlist "$name" salva.');
  }

  Future<void> _openPlaylist() async {
    if (_savedPlaylists.isEmpty) {
      _snack('Não existem playlists salvas.');
      return;
    }

    final name = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, updateDialog) => AlertDialog(
          backgroundColor: const Color(0xFF252536),
          title: const Text('Abrir playlist salva'),
          content: SizedBox(
            width: double.maxFinite,
            child: _savedPlaylists.isEmpty
                ? const Text('Nenhuma playlist salva.')
                : ListView(
                    shrinkWrap: true,
                    children: _savedPlaylists.keys
                        .map(
                          (key) => ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(key),
                            onTap: () => Navigator.pop(dialogContext, key),
                            trailing: IconButton(
                              tooltip: 'Excluir playlist',
                              icon: const Icon(
                                Icons.delete_outline,
                                color: Colors.redAccent,
                              ),
                              onPressed: () async {
                                final confirmed = await showDialog<bool>(
                                  context: dialogContext,
                                  builder: (confirmContext) => AlertDialog(
                                    backgroundColor: const Color(0xFF252536),
                                    title: const Text('Excluir playlist?'),
                                    content: Text(
                                      'Deseja apagar a playlist "$key"? Esta ação não pode ser desfeita.',
                                    ),
                                    actions: [
                                      TextButton(
                                        onPressed: () => Navigator.pop(
                                          confirmContext,
                                          false,
                                        ),
                                        child: const Text('CANCELAR'),
                                      ),
                                      TextButton(
                                        onPressed: () =>
                                            Navigator.pop(confirmContext, true),
                                        child: const Text('EXCLUIR'),
                                      ),
                                    ],
                                  ),
                                );
                                if (confirmed != true || !mounted) return;

                                setState(() => _savedPlaylists.remove(key));
                                await _prefs?.setString(
                                  'wlp_saved_playlists',
                                  jsonEncode(
                                    _savedPlaylists.map(
                                      (playlistName, tracks) => MapEntry(
                                        playlistName,
                                        tracks
                                            .map((track) => track.toJson())
                                            .toList(),
                                      ),
                                    ),
                                  ),
                                );
                                if (!mounted) return;
                                updateDialog(() {});
                                _snack('Playlist "$key" excluída.');
                              },
                            ),
                          ),
                        )
                        .toList(),
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('FECHAR'),
            ),
          ],
        ),
      ),
    );

    if (!mounted || name == null || !_savedPlaylists.containsKey(name)) return;
    if (_tracks.isNotEmpty) {
      final replace = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: const Color(0xFF252536),
          title: const Text('Substituir playlist atual?'),
          content: const Text(
            'A playlist aberta será substituída pela playlist salva.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('CANCELAR'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('SUBSTITUIR'),
            ),
          ],
        ),
      );
      if (!mounted || replace != true) return;
    }
    await _stop();
    final restored = <Track>[];
    for (final track in _savedPlaylists[name]!) {
      if (await _ensureLocalFile(track)) restored.add(track);
    }
    setState(() {
      _tracks
        ..clear()
        ..addAll(restored);
      _selected = -1;
      _playing = -1;
      _priority.clear();
    });
    await _persistLastPlaylist();
    _snack('Playlist "$name" aberta (${restored.length} músicas).');
  }

  Future<void> _sortByName() async {
    setState(() {
      _tracks.sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );
      _selected = -1;
      _priority.clear();
    });
    await _persistLastPlaylist();
  }

  Future<void> _sortByFolder() async {
    setState(() {
      _tracks.sort((a, b) {
        final folder = a.folder.toLowerCase().compareTo(b.folder.toLowerCase());
        return folder != 0
            ? folder
            : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });
      _selected = -1;
      _priority.clear();
    });
    await _persistLastPlaylist();
  }

  void _togglePriority(int index) {
    setState(() {
      if (_priority.contains(index)) {
        _priority.remove(index);
      } else {
        _priority.add(index);
      }
    });
    unawaited(_prefs?.setString('wlp_priority', jsonEncode(_priority)));
    _snack(
      _priority.contains(index)
          ? 'Prioridade adicionada: ${_tracks[index].name}'
          : 'Prioridade removida.',
    );
  }

  Future<void> _searchMusic() async {
    if (_tracks.isEmpty) {
      _snack('Adicione músicas à playlist antes de pesquisar.');
      return;
    }

    final controller = TextEditingController();
    final selectedTrack = await showDialog<int?>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final query = controller.text.trim().toLowerCase();
          final results = query.isEmpty
              ? <int>[]
              : List<int>.generate(_tracks.length, (i) => i)
                  .where((i) => _tracks[i].name.toLowerCase().contains(query))
                  .toList();

          return AlertDialog(
            backgroundColor: const Color(0xFF252536),
            title: const Text('Pesquisar música'),
            content: SizedBox(
              width: double.maxFinite,
              height: 340,
              child: Column(
                children: [
                  TextField(
                    controller: controller,
                    autofocus: true,
                    onChanged: (_) => setDialogState(() {}),
                    decoration: const InputDecoration(
                      hintText: 'Digite o nome da música',
                      prefixIcon: Icon(Icons.search),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: results.isEmpty
                        ? const Center(
                            child: Text(
                              'Digite um nome para pesquisar.',
                              style: TextStyle(color: Colors.white54),
                            ),
                          )
                        : ListView.builder(
                            itemCount: results.length,
                            itemBuilder: (context, resultIndex) {
                              final trackIndex = results[resultIndex];
                              final track = _tracks[trackIndex];
                              return GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: () =>
                                    Navigator.pop(dialogContext, trackIndex),
                                onDoubleTap: () => _togglePriority(trackIndex),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 9,
                                    horizontal: 4,
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          track.name,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(
                                            color: lime,
                                            fontSize: 13,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Text(
                                        track.duration,
                                        style: const TextStyle(
                                          color: Colors.white70,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text('CANCELAR'),
              ),
            ],
          );
        },
      ),
    );

    controller.dispose();
    if (!mounted || selectedTrack == null) return;
    await _playIndex(selectedTrack);
  }

  Future<void> _openHelp() async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: const Color(0xFF20212B),
        title: Row(
          children: const [
            Icon(Icons.help_outline, color: lime),
            SizedBox(width: 9),
            Expanded(
              child: Text(
                'COMO USAR O WLP MUSIC',
                style: TextStyle(
                  color: lime,
                  fontWeight: FontWeight.w900,
                  fontSize: 15,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 390,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'CRIADOR: Washington Luis Pereira',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 4),
                GestureDetector(
                  onTap: _openCreatorWebsite,
                  child: const Padding(
                    padding: EdgeInsets.symmetric(vertical: 4),
                    child: Text(
                      'CONTATO: www.wlp.com.br',
                      style: TextStyle(
                        color: lime,
                        fontSize: 12,
                        decoration: TextDecoration.underline,
                      ),
                    ),
                  ),
                ),
                const Divider(color: frame, height: 18),
                const _HelpSection(
                  title: 'PLAYLIST E PRIORIDADE',
                  lines: [
                    '• Um toque em uma música: seleciona a faixa.',
                    '• Dois toques rápidos: adiciona ou remove a faixa da fila de prioridade. Faixas prioritárias são destacadas em laranja e tocam antes da sequência normal.',
                    '• A música selecionada fica destacada em azul.',
                  ],
                ),
                _HelpSection(
                  title: 'BOTÃO PLAY / PAUSE',
                  lines: [
                    '• Se você selecionar outra música e apertar Play, o WLP Music começa a tocar a faixa selecionada.',
                    '• Se a faixa selecionada já for a atual, Play/Pause pausa ou continua a reprodução.',
                    '• Se a reprodução estiver parada, Play inicia a faixa selecionada; se não houver seleção, inicia a próxima prioridade ou a primeira faixa.',
                  ],
                ),
                _HelpSection(
                  title: 'CONTROLES DE REPRODUÇÃO',
                  lines: [
                    '• Faixa anterior: volta para a música anterior. Se a música atual já tocou por mais de 3 segundos, reinicia a faixa atual.',
                    '• Play/Pause: inicia, pausa ou continua a reprodução.',
                    '• Stop: interrompe a reprodução.',
                    '• Próxima faixa: toca primeiro uma faixa da fila de prioridade; sem prioridades, segue o modo aleatório ou a ordem da playlist.',
                    '• Shuffle: ativa ou desativa a reprodução em ordem aleatória.',
                    '• Barra de progresso abaixo do nome: arraste para avançar ou voltar na música.',
                  ],
                ),
                _HelpSection(
                  title: 'VOLUME, PESQUISA E EQUALIZADOR',
                  lines: [
                    '• Volume: arraste o controle para aumentar ou diminuir o volume do player.',
                    '• Pesquisa (⌕): procure uma música pelo nome. Um toque no resultado reproduz; dois toques adicionam prioridade.',
                    '• EQ: abre o equalizador. Ative o processamento, escolha uma predefinição ou ajuste as bandas de frequência.',
                  ],
                ),
                const _HelpSection(
                  title: 'BOTÕES DA PLAYLIST',
                  lines: [
                    '• ADD MÚS.: adiciona um arquivo de áudio.',
                    '• ADD PASTA: importa os áudios de uma pasta.',
                    '• REM. MÚS.: permite remover a música selecionada ou uma pasta, com opção de incluir subpastas.',
                    '• LIMPAR PLAYLIST: remove todas as músicas da playlist atual, após confirmação.',
                    '• SALVAR PLAYLIST: salva a playlist atual com um nome.',
                    '• ABRIR PLAYLIST: carrega uma playlist salva; também permite excluir playlists salvas.',
                    '• POR NOME: organiza as músicas em ordem alfabética.',
                    '• POR PASTA: organiza primeiro pela pasta e depois pelo nome.',
                  ],
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('FECHAR', style: TextStyle(color: lime)),
          ),
        ],
      ),
    );
  }

  Future<void> _openCreatorWebsite() async {
    final uri = Uri.parse('https://www.wlp.com.br');
    try {
      final opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!opened) _snack('Não foi possível abrir www.wlp.com.br.');
    } catch (error) {
      _snack('Erro ao abrir o site: $error');
    }
  }

  Future<void> _openEqualizer() async {
    if (!Platform.isAndroid) {
      _snack(
        'O equalizador com processamento real está disponível nesta versão Android.',
      );
      return;
    }
    if (_tracks.isEmpty) {
      _snack('Adicione uma música para inicializar o equalizador.');
      return;
    }

    try {
      // O just_audio cria a sessão Android ao carregar uma faixa. Se ainda
      // não houver sessão ativa (por exemplo, após restaurar a playlist),
      // carregamos uma faixa sem iniciar a reprodução.
      if (_audio.processingState == ProcessingState.idle) {
        var loaded = false;
        for (final track in _tracks) {
          if (!await _ensureLocalFile(track)) continue;
          try {
            await _audio.setFilePath(track.localPath);
            await _audio.stop();
            loaded = true;
            break;
          } catch (_) {
            continue;
          }
        }
        if (!loaded) {
          _snack(
            'Não foi possível inicializar o equalizador com as músicas desta playlist.',
          );
          return;
        }
      }

      final parameters = await _equalizer.parameters;
      if (parameters.bands.isEmpty) {
        _snack('Este dispositivo não disponibilizou bandas de equalização.');
        return;
      }
      _eqBands = parameters.bands;
      _eqMinDb = parameters.minDecibels;
      _eqMaxDb = parameters.maxDecibels;

      if (!_eqSettingsApplied) {
        if (_eqSavedGains.isNotEmpty) {
          for (var i = 0;
              i < _eqBands.length && i < _eqSavedGains.length;
              i++) {
            final gain = _eqSavedGains[i].clamp(_eqMinDb, _eqMaxDb).toDouble();
            await _eqBands[i].setGain(gain);
          }
        }
        await _equalizer.setEnabled(_eqSavedEnabled);
        _eqSettingsApplied = true;
      }
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => StatefulBuilder(
          builder: (context, setDialogState) => AlertDialog(
            backgroundColor: const Color(0xFF20212B),
            titlePadding: const EdgeInsets.fromLTRB(18, 16, 12, 8),
            contentPadding: const EdgeInsets.fromLTRB(18, 8, 18, 4),
            title: Row(
              children: [
                const Icon(Icons.equalizer, color: lime),
                const SizedBox(width: 9),
                const Expanded(
                  child: Text(
                    'EQUALIZADOR',
                    style: TextStyle(
                      color: lime,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1,
                      fontSize: 16,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Fechar',
                  onPressed: () => Navigator.pop(dialogContext),
                  icon: const Icon(Icons.close, color: Colors.white70),
                ),
              ],
            ),
            content: SizedBox(
              width: 390,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'PROCESSAMENTO DE ÁUDIO REAL',
                            style: TextStyle(
                              color: Colors.white60,
                              fontSize: 9,
                              letterSpacing: .7,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        Switch(
                          value: _equalizer.enabled,
                          activeThumbColor: lime,
                          onChanged: (enabled) {
                            unawaited(
                              _setEqualizerEnabled(enabled).then((_) {
                                setDialogState(() {});
                              }),
                            );
                          },
                        ),
                      ],
                    ),
                    const Divider(color: frame, height: 12),
                    const Text(
                      'PREDEFINIÇÃO',
                      style: TextStyle(
                        color: Colors.white70,
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 5),
                    DropdownButton<String>(
                      value: _eqPresetName,
                      isExpanded: true,
                      dropdownColor: const Color(0xFF30313E),
                      style: const TextStyle(color: lime, fontSize: 13),
                      items: const [
                        'Normal',
                        'Bass Boost',
                        'Rock',
                        'Pop',
                        'Jazz',
                        'Clássico',
                        'Dance',
                        'Vocal',
                        'Personalizado',
                      ]
                          .map(
                            (name) => DropdownMenuItem(
                              value: name,
                              child: Text(name),
                            ),
                          )
                          .toList(),
                      onChanged: (name) {
                        if (name == null) return;
                        setDialogState(() => _eqPresetName = name);
                        unawaited(
                          _applyEqualizerPreset(name).then((_) {
                            setDialogState(() {});
                          }),
                        );
                      },
                    ),
                    const Divider(color: frame, height: 18),
                    Row(
                      children: [
                        const Expanded(
                          child: Text(
                            'BANDAS DE FREQUÊNCIA',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        Text(
                          '${_eqBands.length} bandas  •  ${_eqMinDb.toStringAsFixed(0)} a ${_eqMaxDb.toStringAsFixed(0)} dB',
                          style: const TextStyle(
                            color: Colors.white54,
                            fontSize: 9,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    for (final band in _eqBands)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 1),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 54,
                              child: Text(
                                _formatEqFrequency(band.centerFrequency),
                                style: const TextStyle(
                                  color: lime,
                                  fontSize: 10,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            Expanded(
                              child: SliderTheme(
                                data: SliderThemeData(
                                  trackHeight: 3,
                                  activeTrackColor: lime,
                                  inactiveTrackColor: Colors.white24,
                                  thumbColor: const Color(0xFFD5D9E0),
                                  overlayColor: lime.withValues(alpha: .12),
                                  thumbShape: const RoundSliderThumbShape(
                                    enabledThumbRadius: 6,
                                  ),
                                ),
                                child: Slider(
                                  min: _eqMinDb,
                                  max: _eqMaxDb,
                                  divisions: ((_eqMaxDb - _eqMinDb) * 2)
                                      .round()
                                      .clamp(1, 100),
                                  value: band.gain
                                      .clamp(_eqMinDb, _eqMaxDb)
                                      .toDouble(),
                                  onChanged: (gain) {
                                    setDialogState(() {
                                      _eqPresetName = 'Personalizado';
                                    });
                                    unawaited(
                                      band.setGain(gain).then((_) async {
                                        await _persistEqualizerSettings();
                                        setDialogState(() {});
                                      }),
                                    );
                                  },
                                ),
                              ),
                            ),
                            SizedBox(
                              width: 42,
                              child: Text(
                                '${band.gain.toStringAsFixed(1)} dB',
                                textAlign: TextAlign.end,
                                style: const TextStyle(
                                  color: Colors.white70,
                                  fontSize: 9,
                                  fontFamily: 'monospace',
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    const SizedBox(height: 5),
                    const Text(
                      'Os ajustes são aplicados diretamente à saída de áudio do WLP Music.',
                      style: TextStyle(color: Colors.white54, fontSize: 10),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton.icon(
                onPressed: () {
                  setDialogState(() => _eqPresetName = 'Normal');
                  unawaited(
                    _applyEqualizerPreset('Normal').then((_) {
                      setDialogState(() {});
                    }),
                  );
                },
                icon: const Icon(Icons.restart_alt, size: 17),
                label: const Text('REINICIAR'),
                style: TextButton.styleFrom(foregroundColor: lime),
              ),
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: const Text(
                  'CONCLUIR',
                  style: TextStyle(color: Colors.white70),
                ),
              ),
            ],
          ),
        ),
      );
    } catch (error) {
      _snack('Não foi possível abrir o equalizador: $error');
    }
  }

  String _formatEqFrequency(double frequency) {
    if (frequency >= 1000) {
      final khz = frequency / 1000;
      return '${khz >= 10 ? khz.toStringAsFixed(0) : khz.toStringAsFixed(1)} kHz';
    }
    return '${frequency.round()} Hz';
  }

  Future<void> _setEqualizerEnabled(bool enabled) async {
    await _equalizer.setEnabled(enabled);
    _eqSavedEnabled = enabled;
    await _persistEqualizerSettings();
  }

  double _presetGain(String preset, double frequency) {
    switch (preset) {
      case 'Bass Boost':
        if (frequency < 100) return 6;
        if (frequency < 250) return 4;
        if (frequency < 500) return 2;
        if (frequency >= 8000) return 1;
        return 0;
      case 'Rock':
        if (frequency < 100) return 4;
        if (frequency < 250) return 3;
        if (frequency < 1000) return -1;
        if (frequency < 4000) return 2;
        return 4;
      case 'Pop':
        if (frequency < 100) return 2;
        if (frequency < 250) return 1;
        if (frequency < 1000) return 3;
        if (frequency < 4000) return 2;
        return 1;
      case 'Jazz':
        if (frequency < 100) return 3;
        if (frequency < 250) return 2;
        if (frequency < 1000) return -1;
        if (frequency < 4000) return 2;
        return 3;
      case 'Clássico':
        if (frequency < 100) return 3;
        if (frequency < 250) return 1;
        if (frequency < 1000) return -1;
        if (frequency < 5000) return 2;
        return 3;
      case 'Dance':
        if (frequency < 100) return 5;
        if (frequency < 250) return 3;
        if (frequency < 1000) return 0;
        if (frequency < 5000) return 3;
        return 4;
      case 'Vocal':
        if (frequency < 150) return -2;
        if (frequency < 500) return 1;
        if (frequency < 2000) return 3;
        if (frequency < 5000) return 2;
        return -1;
      case 'Normal':
      default:
        return 0;
    }
  }

  Future<void> _applyEqualizerPreset(String preset) async {
    _eqPresetName = preset;
    for (final band in _eqBands) {
      final gain = _presetGain(
        preset,
        band.centerFrequency,
      ).clamp(_eqMinDb, _eqMaxDb).toDouble();
      await band.setGain(gain);
    }
    await _persistEqualizerSettings();
    if (mounted) setState(() {});
  }

  Future<void> _persistEqualizerSettings() async {
    _eqSavedEnabled = _equalizer.enabled;
    _eqSavedGains = _eqBands.map((band) => band.gain).toList();
    await _prefs?.setBool('wlp_eq_enabled', _eqSavedEnabled);
    await _prefs?.setString('wlp_eq_preset', _eqPresetName);
    await _prefs?.setString('wlp_eq_gains', jsonEncode(_eqSavedGains));
  }

  String _time(Duration duration) {
    final seconds = duration.inSeconds;
    return '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(7, 5, 7, 6),
            child: Column(
              children: [
                _playerPanel(),
                const SizedBox(height: 7),
                Expanded(child: _playlistPanel()),
              ],
            ),
          ),
        ),
      );

  Widget _playerPanel() {
    final currentTrack =
        _playing >= 0 && _playing < _tracks.length ? _tracks[_playing] : null;
    final marqueeText = currentTrack == null
        ? 'WLP MUSIC'
        : '${currentTrack.name}  •  ${currentTrack.folder.isEmpty ? 'MÚSICAS' : currentTrack.folder}';
    final maxMs = _duration.inMilliseconds.toDouble();
    final positionMs = _position.inMilliseconds.toDouble().clamp(
          0.0,
          maxMs > 0 ? maxMs : 1.0,
        );

    return RetroFrame(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Expanded(child: RetroTitle('WLP MUSIC')),
              Padding(
                padding: const EdgeInsets.only(right: 7),
                child: MetalButton(
                  onPressed: _openHelp,
                  width: 32,
                  height: 27,
                  child: const Icon(
                    Icons.help_outline,
                    color: Color(0xFF1B2430),
                    size: 19,
                  ),
                ),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(9, 8, 9, 3),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  height: 43,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF030506),
                    border: Border.all(color: frame),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: _LedMarquee(
                              text: marqueeText,
                              style: const TextStyle(
                                color: lime,
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            '${_time(_position)} / ${_time(_duration)}',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontFamily: 'monospace',
                              fontSize: 11,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      if (_duration > Duration.zero)
                        SliderTheme(
                          data: SliderThemeData(
                            trackHeight: 3,
                            activeTrackColor: lime,
                            inactiveTrackColor: const Color(0xFF353644),
                            thumbColor: lime,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 5,
                            ),
                            overlayShape: SliderComponentShape.noOverlay,
                          ),
                          child: Slider(
                            min: 0,
                            max: maxMs,
                            value: positionMs,
                            onChanged: (value) => _audio.seek(
                              Duration(milliseconds: value.round()),
                            ),
                          ),
                        )
                      else
                        Container(
                          height: 3,
                          decoration: const BoxDecoration(
                            color: Color(0xFF353644),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 7),
                Row(
                  children: [
                    const Text(
                      'Volume:',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: SliderTheme(
                        data: SliderThemeData(
                          trackHeight: 5,
                          activeTrackColor: const Color(0xFFE5E75B),
                          inactiveTrackColor: const Color(0xFF625F34),
                          thumbColor: const Color(0xFFBFC5D0),
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6,
                          ),
                          overlayShape: SliderComponentShape.noOverlay,
                          overlayColor: lime.withValues(alpha: .12),
                        ),
                        child: Slider(
                          value: _volume,
                          onChanged: (value) {
                            setState(() => _volume = value);
                            _audio.setVolume(value);
                            unawaited(_prefs?.setDouble('wlp_volume', value));
                          },
                        ),
                      ),
                    ),
                    const SizedBox(width: 5),
                    _smallMetalButton('⌕', _searchMusic),
                    const SizedBox(width: 5),
                    _smallMetalButton('EQ', _openEqualizer),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(13, 1, 13, 8),
            child: Column(
              children: [
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: [
                        _transport(Icons.skip_previous, _previous),
                        _audio.playing
                            ? Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: MetalButton(
                                  onPressed: _playPause,
                                  width: 39,
                                  height: 34,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: const [
                                        Icon(
                                          Icons.play_arrow,
                                          color: Color(0xFF18202B),
                                          size: 25,
                                        ),
                                        Icon(
                                          Icons.pause,
                                          color: Color(0xFF18202B),
                                          size: 25,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              )
                            : _transport(Icons.play_arrow, _playPause),
                        _transport(Icons.stop, _stop),
                        _transport(Icons.skip_next, _next),
                      ],
                    ),
                    _toggleMetal('SHUFFLE', _shuffle, () {
                      setState(() => _shuffle = !_shuffle);
                      unawaited(_prefs?.setBool('wlp_shuffle', _shuffle));
                    }),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _playlistPanel() => RetroFrame(
        child: Column(
          children: [
            const RetroTitle('PLAYLIST'),
            Expanded(
              child: Container(
                margin: const EdgeInsets.fromLTRB(8, 7, 8, 4),
                decoration: BoxDecoration(
                  color: const Color(0xFF020403),
                  border: Border.all(color: const Color(0xFF6D6E7D), width: 2),
                  boxShadow: const [
                    BoxShadow(color: Colors.black, blurRadius: 5)
                  ],
                ),
                child: _tracks.isEmpty
                    ? const Center(
                        child: Text(
                          'PLAYLIST VAZIA',
                          style: TextStyle(color: lime, fontSize: 14),
                        ),
                      )
                    : ListView.builder(
                        controller: _playlistScrollController,
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        itemCount: _tracks.length,
                        itemBuilder: (context, index) {
                          final track = _tracks[index];
                          final isSelected = _selected == index;
                          final isCurrent = _playing == index;
                          final isPriority = _priority.contains(index);
                          return GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              setState(() => _selected = index);
                              unawaited(_prefs?.setInt('wlp_selected', index));
                            },
                            onDoubleTap: () => _togglePriority(index),
                            child: Container(
                              height: 22,
                              color:
                                  isSelected ? blueSelect : Colors.transparent,
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 5),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      '${index + 1}. ${track.name}',
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        color: isCurrent || isSelected
                                            ? Colors.white
                                            : (isPriority
                                                ? const Color(0xFFFFB84D)
                                                : lime),
                                        fontSize: 14.5,
                                        height: 1.05,
                                        fontWeight: isCurrent
                                            ? FontWeight.bold
                                            : FontWeight.normal,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 5),
                                  Text(
                                    track.duration,
                                    style: TextStyle(
                                      color: isCurrent || isSelected
                                          ? Colors.white
                                          : (isPriority
                                              ? const Color(0xFFFFB84D)
                                              : lime),
                                      fontSize: 14.5,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(7, 3, 7, 7),
              child: Row(
                children: [
                  _bottomButton('ADD\nMÚS.', _addMusic),
                  _bottomButton('ADD\nPASTA', _addFolder),
                  _bottomButton('REM.\nMÚS.', _removeSelected),
                  _bottomButton('LIMPAR\nPLAYLIST', _clearPlaylist),
                  _bottomButton('SALVAR\nPLAYLIST', _savePlaylist),
                  _bottomButton('ABRIR\nPLAYLIST', _openPlaylist),
                  _bottomButton('POR\nNOME', _sortByName),
                  _bottomButton('POR\nPASTA', _sortByFolder),
                ],
              ),
            ),
            if (_busy)
              const LinearProgressIndicator(
                minHeight: 2,
                color: lime,
                backgroundColor: Colors.black,
              ),
          ],
        ),
      );

  Widget _transport(IconData icon, VoidCallback action) => Padding(
        padding: const EdgeInsets.only(right: 4),
        child: MetalButton(
          onPressed: action,
          width: 39,
          height: 34,
          child: Icon(icon, color: const Color(0xFF18202B), size: 26),
        ),
      );

  Widget _smallMetalButton(String label, VoidCallback action) => MetalButton(
        onPressed: action,
        width: 44,
        height: 25,
        child: Text(
          label,
          style: const TextStyle(
            color: Color(0xFF1D2530),
            fontWeight: FontWeight.bold,
            fontSize: 12,
          ),
        ),
      );

  Widget _toggleMetal(String label, bool active, VoidCallback action) =>
      MetalButton(
        onPressed: action,
        height: 28,
        width: label == '↻' ? 43 : 76,
        child: SizedBox(
          width: 70,
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  active ? Icons.check_box : Icons.check_box_outline_blank,
                  size: 12,
                  color: lime,
                ),
                const SizedBox(width: 2),
                Text(
                  label,
                  maxLines: 1,
                  softWrap: false,
                  style: const TextStyle(
                    color: Color(0xFF1B2430),
                    fontWeight: FontWeight.bold,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Widget _bottomButton(String label, VoidCallback action) => Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1.5),
          child: MetalButton(
            onPressed: _busy ? () {} : action,
            height: 42,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  softWrap: true,
                  style: const TextStyle(
                    color: Color(0xFF17202A),
                    fontSize: 8,
                    fontWeight: FontWeight.w900,
                    height: 1.05,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

class _LedMarquee extends StatefulWidget {
  const _LedMarquee({required this.text, required this.style});

  final String text;
  final TextStyle style;

  @override
  State<_LedMarquee> createState() => _LedMarqueeState();
}

class _LedMarqueeState extends State<_LedMarquee>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  )..repeat();

  @override
  void didUpdateWidget(covariant _LedMarquee oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _controller
        ..reset()
        ..repeat();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final painter = TextPainter(
            text: TextSpan(text: widget.text, style: widget.style),
            textDirection: TextDirection.ltr,
            maxLines: 1,
          )..layout();
          final textWidth = painter.width;
          if (textWidth <= constraints.maxWidth) {
            return Align(
              alignment: Alignment.centerLeft,
              child: Text(widget.text, maxLines: 1, style: widget.style),
            );
          }
          final distance = textWidth + 36;
          return ClipRect(
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, child) => Transform.translate(
                offset: Offset(-distance * _controller.value, 0),
                child: child,
              ),
              child: SizedBox(
                width: textWidth * 2 + 36,
                child: Row(
                  children: [
                    Text(
                      widget.text,
                      maxLines: 1,
                      softWrap: false,
                      style: widget.style,
                    ),
                    const SizedBox(width: 36),
                    Text(
                      widget.text,
                      maxLines: 1,
                      softWrap: false,
                      style: widget.style,
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
}

class _HelpSection extends StatelessWidget {
  const _HelpSection({required this.title, required this.lines});
  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                color: lime,
                fontWeight: FontWeight.w900,
                fontSize: 11,
                letterSpacing: .5,
              ),
            ),
            const SizedBox(height: 5),
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  line,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 11,
                    height: 1.3,
                  ),
                ),
              ),
          ],
        ),
      );
}

class RetroFrame extends StatelessWidget {
  const RetroFrame({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [
              Color(0xFF777789),
              Color(0xFF222330),
              Color(0xFF515163),
              Color(0xFF171821),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          border: Border.all(color: const Color(0xFF9292A0), width: 1.5),
          borderRadius: BorderRadius.circular(5),
          boxShadow: const [
            BoxShadow(color: Colors.black, blurRadius: 7, offset: Offset(1, 2)),
          ],
        ),
        padding: const EdgeInsets.all(3),
        child: Container(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF292A3B), Color(0xFF1B1C2A)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
            border: Border.all(color: const Color(0xFF090A10), width: 2),
          ),
          child: child,
        ),
      );
}

class RetroTitle extends StatelessWidget {
  const RetroTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        height: 23,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFF171824), Color(0xFF444456), Color(0xFF171824)],
          ),
          border: Border(bottom: BorderSide(color: Color(0xFF777789))),
        ),
        child: Row(
          children: [
            const SizedBox(width: 7),
            Expanded(
              child: Container(
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFFE7E0A1),
                  borderRadius: BorderRadius.circular(4),
                  boxShadow: const [
                    BoxShadow(color: Color(0xFFB8B05D), blurRadius: 3),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                text,
                style: const TextStyle(
                  color: Color(0xFFF0F0F5),
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                  letterSpacing: .5,
                ),
              ),
            ),
            Expanded(
              child: Container(
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFFE7E0A1),
                  borderRadius: BorderRadius.circular(4),
                  boxShadow: const [
                    BoxShadow(color: Color(0xFFB8B05D), blurRadius: 3),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 7),
          ],
        ),
      );
}

class MetalButton extends StatelessWidget {
  const MetalButton({
    super.key,
    required this.child,
    required this.onPressed,
    this.width,
    this.height = 34,
  });
  final Widget child;
  final VoidCallback onPressed;
  final double? width;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: width,
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color(0xFFF3F5F7),
                Color(0xFF8E9AA8),
                Color(0xFFD9E0E7),
                Color(0xFF68717E),
              ],
            ),
            border: Border.all(color: const Color(0xFF303746), width: 1.4),
            borderRadius: BorderRadius.circular(3),
            boxShadow: const [
              BoxShadow(
                  color: Colors.black54, blurRadius: 2, offset: Offset(1, 2)),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onPressed,
              child: Center(child: child),
            ),
          ),
        ),
      );
}

class EqualizerWavePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = const Color(0xFF24302B)
      ..strokeWidth = .4;
    for (double x = 5; x < size.width; x += 8) {
      canvas.drawLine(Offset(x, 2), Offset(x, size.height - 2), grid);
    }
    for (double y = 6; y < size.height; y += 8) {
      canvas.drawLine(Offset(2, y), Offset(size.width - 2, y), grid);
    }
    final wave = Paint()
      ..color = Colors.white
      ..strokeWidth = 1.7
      ..style = PaintingStyle.stroke;
    final path = Path();
    for (double x = 0; x <= size.width; x += 2) {
      final y = size.height * .70 + (x % 17 - 8) * .55 + (x % 9 - 4) * .35;
      if (x == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(path, wave);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
