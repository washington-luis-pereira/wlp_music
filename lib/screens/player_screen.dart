part of '../main.dart';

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
  final List<Track> _shuffleBag = [];
  final List<Track> _playHistory = [];
  int _historyCursor = -1;
  final Map<String, List<Track>> _savedPlaylists = {};

  int _selected = -1;
  int _playing = -1;
  bool _shuffle = false;
  bool _busy = false;
  bool _ready = false;
  bool _advancePending = false;
  Timer? _messageTimer;
  double _volume = .8;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  StreamSubscription<PlayerState>? _playerStateSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration?>? _durationSub;
  StreamSubscription<PlaybackEvent>? _playbackEventSub;
  Directory? _musicDir;
  SharedPreferences? _prefs;
  List<AndroidEqualizerBand> _eqBands = [];
  double _eqMinDb = -15;
  double _eqMaxDb = 15;
  bool _eqSavedEnabled = false;
  List<double> _eqSavedGains = [];
  String _eqPresetName = 'Normal';
  bool _eqSettingsApplied = false;

  @override
  void initState() {
    super.initState();
    wlpAudioHandler.onPlay = _playPause;
    wlpAudioHandler.onPause = () async {
      if (_ready && !_busy && _audio.playing) {
        await _audio.pause();
        await _persistPlayerState();
      }
    };
    wlpAudioHandler.onStop = _stop;
    wlpAudioHandler.onNext = _next;
    wlpAudioHandler.onPrevious = _previous;
    WidgetsBinding.instance.addObserver(this);
    if (Platform.isAndroid) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_requestNotificationPermission());
        }
      });
    }
    _initialize();
    _playerStateSub = _audio.playerStateStream.listen((state) {
      if (!mounted) return;
      if (state.processingState == ProcessingState.completed) {
        _advanceAfterCompletion();
      }
      setState(() {});
    });
    _positionSub = _audio.positionStream.listen((value) {
      // A interface acompanha positionStream via StreamBuilder; aqui
      // mantemos somente o valor usado pelos comandos de transporte.
      _position = value;
    });
    _playbackEventSub = _audio.playbackEventStream.listen((_) {
      _publishMediaSession(_audio.playerState);
    });
    _durationSub = _audio.durationStream.listen((value) {
      if (!mounted) return;
      final duration = value ?? Duration.zero;
      setState(() => _duration = duration);
      if (duration > Duration.zero &&
          _playing >= 0 &&
          _playing < _tracks.length) {
        final currentTrack = _tracks[_playing];
        if (currentTrack.durationMs != duration.inMilliseconds) {
          currentTrack.durationMs = duration.inMilliseconds;
          unawaited(_persistLastPlaylist());
        }
      }
    });
  }

  void _publishMediaSession(PlayerState state) {
    wlpAudioHandler.publishPlayerState(
      playing: state.playing,
      processingState: state.processingState,
      position: _audio.position,
      bufferedPosition: _audio.bufferedPosition,
      speed: _audio.speed,
      hasPlaylist: _tracks.isNotEmpty,
    );
  }

  Future<void> _requestNotificationPermission() async {
    final status = await Permission.notification.status;
    if (status.isDenied) {
      await Permission.notification.request();
    }
  }

  Future<void> _initialize() async {
    _prefs = await SharedPreferences.getInstance();
    // Remove legacy keys that are no longer part of the saved-state model.
    await _prefs!.remove('wlp_playing');
    await _prefs!.remove('wlp_position_ms');
    await _prefs!.remove('wlp_was_playing');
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
        _decodeSavedPlaylists(playlists);
        await _prefs!.setString('wlp_saved_playlists_backup', playlists);
      } catch (_) {
        // Não sobrescreve o JSON original se ele estiver corrompido.
        final backup = _prefs!.getString('wlp_saved_playlists_backup');
        var recovered = false;
        if (backup != null) {
          try {
            _decodeSavedPlaylists(backup);
            await _prefs!.setString('wlp_saved_playlists', backup);
            recovered = true;
          } catch (_) {
            _savedPlaylists.clear();
          }
        }
        if (!recovered) {
          await _prefs!.setString('wlp_saved_playlists_corrupt', playlists);
          _savedPlaylists.clear();
          const empty = '{}';
          await _prefs!.setString('wlp_saved_playlists', empty);
          await _prefs!.setString('wlp_saved_playlists_backup', empty);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _snack(
                  'Dados de playlists corrompidos foram preservados separadamente. Você já pode salvar novas playlists.');
            }
          });
        }
      }
    }
    if (saved != null) {
      try {
        final decoded = (jsonDecode(saved) as List)
            .map((e) => Track.fromJson(Map<String, dynamic>.from(e)))
            .toList();
        await _prefs!.setString('wlp_last_playlist_backup', saved);
        for (final track in decoded) {
          // Mantém a referência mesmo se o arquivo estiver temporariamente
          // inacessível. _playIndex tentará recuperar o arquivo ao reproduzir.
          await _ensureLocalFile(track);
        }
        _tracks.addAll(decoded);
      } catch (_) {
        final backup = _prefs!.getString('wlp_last_playlist_backup');
        var recovered = false;
        if (backup != null) {
          try {
            final decoded = (jsonDecode(backup) as List)
                .map((e) => Track.fromJson(Map<String, dynamic>.from(e)))
                .toList();
            _tracks
              ..clear()
              ..addAll(decoded);
            await _prefs!.setString('wlp_last_playlist', backup);
            recovered = true;
          } catch (_) {
            _tracks.clear();
          }
        }
        if (!recovered) {
          await _prefs!.setString('wlp_last_playlist_corrupt', saved);
          _tracks.clear();
          const empty = '[]';
          await _prefs!.setString('wlp_last_playlist', empty);
          await _prefs!.setString('wlp_last_playlist_backup', empty);
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              _snack(
                  'A playlist anterior estava corrompida. O conteúdo foi preservado e uma playlist nova pode ser salva.');
            }
          });
        }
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
    _ready = true;
    if (mounted) setState(() {});
    await _cleanOrphanFiles();
  }

  void _decodeSavedPlaylists(String raw) {
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    final parsed = <String, List<Track>>{};
    decoded.forEach((name, value) {
      parsed[name] = (value as List)
          .map((entry) => Track.fromJson(Map<String, dynamic>.from(entry)))
          .toList();
    });
    _savedPlaylists
      ..clear()
      ..addAll(parsed);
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
    wlpAudioHandler.onPlay = null;
    wlpAudioHandler.onPause = null;
    wlpAudioHandler.onStop = null;
    wlpAudioHandler.onNext = null;
    wlpAudioHandler.onPrevious = null;
    unawaited(_persistPlayerState());
    _playerStateSub?.cancel();
    _positionSub?.cancel();
    _durationSub?.cancel();
    _playbackEventSub?.cancel();
    _messageTimer?.cancel();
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
      // Sem o segmento "document", não há um identificador SAF confiável.
      // Nesse caso, a comparação deve usar a URI completa.
      return '';
    } catch (_) {
      return value.trim().toLowerCase();
    }
  }

  bool _alreadyImported(
    String uri,
    String name, {
    String folder = '',
  }) {
    final identity = _documentIdentity(uri);
    final sourceFolder = _normalizeFolderPath(folder).toLowerCase();
    return _tracks.any((track) {
      // A mesma identidade só é duplicada quando veio da mesma pasta fonte.
      // A mesma gravação em outra pasta continua sendo permitida.
      final existingFolder = _normalizeFolderPath(track.folder).toLowerCase();
      if (existingFolder != sourceFolder) return false;
      if (track.uri == uri) return true;
      final existingIdentity = _documentIdentity(track.uri);
      return identity.isNotEmpty &&
          existingIdentity.isNotEmpty &&
          existingIdentity == identity;
    });
  }

  bool _isAudioName(String name) {
    final parts = name.toLowerCase().split('.');
    return parts.length > 1 && _audioExtensions.contains(parts.last);
  }

  String _normalizeFolderPath(String value) {
    var path = value.trim().replaceAll('\\', '/');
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
          '${DateTime.now().microsecondsSinceEpoch}_${track.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')}';
      final target = '${_musicDir!.path}${Platform.pathSeparator}$safeName';
      await _saf.copyToLocalFile(track.uri, target);
      track.localPath = target;
      var currentChanged = false;
      for (final current in _tracks) {
        if (identical(current, track) || current.uri == track.uri) {
          current.localPath = target;
          currentChanged = true;
        }
      }
      var savedChanged = false;
      for (final playlist in _savedPlaylists.values) {
        for (final savedTrack in playlist) {
          if (identical(savedTrack, track) || savedTrack.uri == track.uri) {
            savedTrack.localPath = target;
            savedChanged = true;
          }
        }
      }
      if (savedChanged) {
        await _persistSavedPlaylists();
      }
      if (currentChanged && _ready) await _persistLastPlaylist();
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
    if (_alreadyImported(
      document.uri,
      document.name,
      folder: folder,
    )) {
      return null;
    }
    final targetName =
        '${DateTime.now().microsecondsSinceEpoch}_${document.name.replaceAll(RegExp(r'[\\\\/:*?"<>|]'), '_')}';
    final target = '${_musicDir!.path}${Platform.pathSeparator}$targetName';
    await _saf.copyToLocalFile(document.uri, target);
    final durationMs = await _readImportedDuration(target);
    final track = Track(
      name: document.name,
      uri: document.uri,
      localPath: target,
      folder: folder,
      durationMs: durationMs,
    );
    return track;
  }

  Future<int> _readImportedDuration(String path) async {
    // Usa um player temporário sem ativar a sessão de áudio do Android.
    // Assim, a leitura dos metadados não interrompe a faixa que já está tocando.
    final probe = AudioPlayer(handleAudioSessionActivation: false);
    try {
      final duration = await probe.setFilePath(path);
      return duration?.inMilliseconds ?? 0;
    } catch (_) {
      return 0;
    } finally {
      await probe.dispose();
    }
  }

  Future<void> _runBusy(Future<void> Function() operation) async {
    if (!_ready || _busy || !mounted) return;
    setState(() => _busy = true);
    try {
      await operation();
    } catch (error) {
      _snack('Não foi possível concluir: $error');
    } finally {
      final shouldAdvance = _advancePending;
      _advancePending = false;
      if (mounted) setState(() => _busy = false);
      // Se a faixa terminou durante uma importação/operação ocupada,
      // executa o avanço depois que o player estiver liberado.
      if (shouldAdvance &&
          mounted &&
          _audio.processingState == ProcessingState.completed) {
        unawaited(_next());
      }
    }
  }

  void _snack(String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    _messageTimer?.cancel();
    messenger.hideCurrentMaterialBanner();
    messenger.showMaterialBanner(
      MaterialBanner(
        backgroundColor: const Color(0xFF292936),
        leading: const Icon(Icons.info_outline, color: lime),
        content: Text(
          message,
          style: const TextStyle(color: Colors.white),
        ),
        actions: [
          TextButton(
            onPressed: messenger.hideCurrentMaterialBanner,
            child: const Text('FECHAR', style: TextStyle(color: lime)),
          ),
        ],
      ),
    );
    _messageTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) messenger.hideCurrentMaterialBanner();
    });
  }

  Future<void> _persistLastPlaylist() async {
    if (_prefs == null) return;
    final encoded = jsonEncode(_tracks.map((track) => track.toJson()).toList());
    final current = _prefs!.getString('wlp_last_playlist');
    if (current != null) {
      try {
        jsonDecode(current) as List;
        await _prefs!.setString('wlp_last_playlist_backup', current);
      } catch (_) {
        // Não substitui o backup válido por conteúdo corrompido.
      }
    }
    await _prefs!.setString('wlp_last_playlist', encoded);
  }

  Future<void> _persistSavedPlaylists() async {
    if (_prefs == null) return;
    final current = _prefs!.getString('wlp_saved_playlists');
    if (current != null) {
      try {
        jsonDecode(current) as Map<String, dynamic>;
        await _prefs!.setString('wlp_saved_playlists_backup', current);
      } catch (_) {
        // Mantém a última cópia válida conhecida.
      }
    }
    final encoded = jsonEncode(
      _savedPlaylists.map(
        (name, tracks) =>
            MapEntry(name, tracks.map((t) => t.toJson()).toList()),
      ),
    );
    await _prefs!.setString('wlp_saved_playlists', encoded);
  }

  Future<void> _cleanOrphanFiles() async {
    if (_prefs?.containsKey('wlp_last_playlist_corrupt') == true ||
        _prefs?.containsKey('wlp_saved_playlists_corrupt') == true) {
      return;
    }
    if (!_ready || _musicDir == null || _busy || !mounted) return;
    setState(() => _busy = true);
    try {
      final used = <String>{
        for (final track in _tracks) track.localPath,
        for (final playlist in _savedPlaylists.values)
          for (final track in playlist) track.localPath,
      };
      await for (final entity in _musicDir!.list(followLinks: false)) {
        if (entity is! File ||
            !_isAudioName(entity.path.split(Platform.pathSeparator).last)) {
          continue;
        }
        if (!used.contains(entity.path)) {
          try {
            await entity.delete();
          } on FileSystemException {
            // Será reavaliado na próxima limpeza.
          }
        }
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _persistPlayerState() async {
    if (!_ready || _prefs == null) return;
    await _persistLastPlaylist();
    await _prefs!.setDouble('wlp_volume', _volume);
    await _prefs!.setBool('wlp_shuffle', _shuffle);
    await _prefs!.setInt('wlp_selected', _selected);
    await _prefs!.setString('wlp_priority', jsonEncode(_priority));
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
        if (_alreadyImported(
          document.uri,
          document.name,
          folder: '',
        )) {
          _snack('Essa música já está na playlist.');
          return;
        }
        final track = await _importDocument(document);
        if (track != null) {
          setState(() {
            _tracks.add(track);
            if (_shuffle && !identical(track, _currentTrack)) {
              _shuffleBag.add(track);
              _shuffleBag.shuffle();
            }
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
        var failed = 0;
        // O SAF pode devolver relativePath sem incluir a pasta selecionada.
        // Guardamos o nome da raiz para que músicas diretamente nela também
        // sejam associadas à pasta correta.
        final rootFolder = _normalizeFolderPath(directory.name);
        await for (final entry in _saf.walk(directory.uri)) {
          try {
            final file = entry.file;
            if (file.isDir || !_isAudioName(file.name)) continue;
            // A verificação definitiva também ocorre em _importDocument,
            // depois que a pasta de origem já foi calculada.
            // Aqui não bloqueamos uma cópia idêntica que venha de outra pasta.
            if (_alreadyImported(
              file.uri,
              file.name,
              folder: _normalizeFolderPath(entry.relativePath),
            )) {
              duplicates++;
              continue;
            }
            var relativeFolder =
                entry.relativePath.trim().replaceAll('\\', '/');
            final fileSuffix = '/${file.name}';
            if (relativeFolder
                .toLowerCase()
                .endsWith(fileSuffix.toLowerCase())) {
              relativeFolder = relativeFolder.substring(
                0,
                relativeFolder.length - fileSuffix.length,
              );
            } else if (relativeFolder.toLowerCase() ==
                file.name.toLowerCase()) {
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
              if (_shuffle && !identical(track, _currentTrack)) {
                _shuffleBag.add(track);
                _shuffleBag.shuffle();
              }
              added++;
            }
          } catch (_) {
            // Uma faixa problemática não cancela a importação das demais.
            failed++;
          }
        }
        if (_tracks.isNotEmpty) _selected = _selected < 0 ? 0 : _selected;
        if (mounted) setState(() {});
        await _persistPlayerState();
        _snack(
          '$added música(s) adicionada(s); $duplicates duplicada(s) ignorada(s); '
          '$failed falha(s).',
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

  Future<bool> _playIndex(int index,
      {bool fromHistory = false, int? historyPosition}) async {
    if (index < 0 || index >= _tracks.length) return false;
    var succeeded = false;
    await _runBusy(() async {
      final track = _tracks[index];
      if (!await _ensureLocalFile(track)) {
        _snack(
          'Não foi possível acessar ${track.name}. Adicione a música novamente.',
        );
        return;
      }
      try {
        await _audio.setAudioSource(
          AudioSource.uri(
            Uri.file(track.localPath),
            tag: MediaItem(
              id: track.uri.isNotEmpty ? track.uri : track.localPath,
              title: track.name,
              album: track.folder.isEmpty ? 'WLP Music' : track.folder,
              artist: 'WLP Music',
            ),
          ),
        );
        wlpAudioHandler.publishTrack(MediaItem(
          id: track.uri.isNotEmpty ? track.uri : track.localPath,
          title: track.name,
          album: track.folder.isEmpty ? 'WLP Music' : track.folder,
          artist: 'WLP Music',
          duration: _audio.duration,
        ));
        await _applySavedEqualizerSettings();
        await _audio.setVolume(_volume);
        setState(() {
          _playing = index;
          _selected = index;
          _position = Duration.zero;
          _duration = _audio.duration ?? Duration.zero;
        });
        _recordPlayedTrack(track,
            fromHistory: fromHistory, historyPosition: historyPosition);
        _scrollPlaylistTo(index);
        unawaited(_audio.play());
        await _persistPlayerState();
        succeeded = true;
      } catch (error) {
        _snack('Erro ao reproduzir ${track.name}: $error');
      }
    });
    return succeeded;
  }

  void _recordPlayedTrack(
    Track track, {
    bool fromHistory = false,
    int? historyPosition,
  }) {
    if (fromHistory) {
      _historyCursor = historyPosition ?? _playHistory.indexOf(track);
    } else {
      if (_historyCursor >= 0 && _historyCursor < _playHistory.length - 1) {
        _playHistory.removeRange(_historyCursor + 1, _playHistory.length);
      }
      if (_playHistory.isEmpty || !identical(_playHistory.last, track)) {
        _playHistory.add(track);
      }
      _historyCursor = _playHistory.length - 1;
    }
    _shuffleBag.removeWhere((item) => identical(item, track));
  }

  void _rebuildShuffleBag() {
    _shuffleBag
      ..clear()
      ..addAll(_tracks.where((track) => !identical(track, _currentTrack)));
    _shuffleBag.shuffle();
  }

  Track? get _currentTrack =>
      _playing >= 0 && _playing < _tracks.length ? _tracks[_playing] : null;

  void _prunePlaybackHistory() {
    _playHistory.removeWhere((track) => !_tracks.contains(track));
    _historyCursor = _playHistory.isEmpty
        ? -1
        : _historyCursor.clamp(0, _playHistory.length - 1).toInt();
    _shuffleBag.removeWhere((track) => !_tracks.contains(track));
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
    if (!_ready || _busy) return;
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
    final hadPriority = _priority.isNotEmpty;
    final index =
        hadPriority ? _priority.removeAt(0) : (_selected >= 0 ? _selected : 0);
    if (hadPriority) {
      unawaited(_prefs?.setString('wlp_priority', jsonEncode(_priority)));
    }
    await _playIndex(index);
  }

  Future<void> _next() async {
    if (!_ready || _busy || _tracks.isEmpty) return;

    // A fila de prioridade sempre tem precedência; faixas com erro são
    // descartadas e a busca continua pelas próximas opções.
    while (_priority.isNotEmpty) {
      final next = _priority.removeAt(0);
      unawaited(_prefs?.setString('wlp_priority', jsonEncode(_priority)));
      if (await _playIndex(next)) return;
    }

    // Primeiro tenta avançar pelo histórico de reprodução.
    if (_shuffle &&
        _historyCursor >= 0 &&
        _historyCursor < _playHistory.length - 1) {
      final targetHistoryPosition = _historyCursor + 1;
      final track = _playHistory[targetHistoryPosition];
      final index = _tracks.indexOf(track);
      if (index >= 0 &&
          await _playIndex(index,
              fromHistory: true, historyPosition: targetHistoryPosition)) {
        return;
      }
    }

    if (_shuffle) {
      if (_shuffleBag.isEmpty) _rebuildShuffleBag();
      while (_shuffleBag.isNotEmpty) {
        final track = _shuffleBag.removeAt(0);
        final index = _tracks.indexOf(track);
        if (index >= 0 && await _playIndex(index)) return;
      }
      if (_tracks.length == 1) {
        await _playIndex(0);
        return;
      }
    }

    // No modo normal, percorre a playlist inteira até encontrar uma faixa
    // reproduzível, sem ficar preso em uma faixa com erro.
    final base = _playing;
    for (var step = 1; step <= _tracks.length; step++) {
      final candidate = (base + step) % _tracks.length;
      if (await _playIndex(candidate)) return;
    }
  }

  Future<void> _previous() async {
    if (!_ready || _busy || _tracks.isEmpty) return;
    if (_position.inSeconds > 3) {
      await _audio.seek(Duration.zero);
      return;
    }

    // O botão Anterior percorre o histórico real, inclusive em modo normal.
    if (_historyCursor > 0 && _historyCursor < _playHistory.length) {
      final targetHistoryPosition = _historyCursor - 1;
      final track = _playHistory[targetHistoryPosition];
      final index = _tracks.indexOf(track);
      if (index >= 0) {
        await _playIndex(index,
            fromHistory: true, historyPosition: targetHistoryPosition);
        return;
      }
    }

    final previous = _playing <= 0 ? _tracks.length - 1 : _playing - 1;
    await _playIndex(previous);
  }

  Future<void> _advanceAfterCompletion() async {
    if (!mounted || _tracks.isEmpty) return;
    if (_busy) {
      _advancePending = true;
      return;
    }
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
    final selectedTrack = _selected >= 0 && _selected < _tracks.length
        ? _tracks[_selected]
        : null;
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
    var action = selectedTrack != null ? 'music' : 'folder';
    String? folder = folders.isEmpty ? null : (folders.toList()..sort()).first;
    var recursive = false;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => AlertDialog(
          backgroundColor: const Color(0xFF252536),
          title: const Text('REMOVER CONTEÚDO'),
          content: ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.of(ctx).size.height * .58,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RadioGroup<String>(
                    groupValue: action,
                    onChanged: (value) {
                      if (value == 'music' && selectedTrack != null) {
                        refresh(() => action = value!);
                      } else if (value == 'folder' && folders.isNotEmpty) {
                        refresh(() => action = value!);
                      }
                    },
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (selectedTrack != null)
                          RadioListTile<String>(
                            value: 'music',
                            title: const Text('Remover música selecionada'),
                            subtitle: Text(selectedTrack.name),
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
            ),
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
      if (selectedTrack == null) return;
      final name = selectedTrack.name;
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
      final currentIndex = _tracks.indexOf(selectedTrack);
      if (ok == true && currentIndex >= 0) {
        await _removeTrackIndices({currentIndex});
      }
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
      _prunePlaybackHistory();
    });
    await _persistPlayerState();
    await _cleanOrphanFiles();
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
      _shuffleBag.clear();
      _playHistory.clear();
      _historyCursor = -1;
      _selected = -1;
      _playing = -1;
    });
    await _persistPlayerState();
    await _cleanOrphanFiles();
  }

  Future<void> _savePlaylist() async {
    if (_tracks.isEmpty) {
      _snack('A playlist está vazia. Nada foi salvo.');
      return;
    }
    final name = await showDialog<String>(
      context: context,
      builder: (_) => const _SavePlaylistDialog(),
    );
    if (!mounted || name == null) return;
    if (name.isEmpty) {
      _snack('Digite um nome para a playlist.');
      return;
    }
    if (_savedPlaylists.containsKey(name)) {
      final overwrite = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          backgroundColor: const Color(0xFF252536),
          title: const Text('Substituir playlist?'),
          content: Text(
              'Já existe uma playlist chamada "$name". Deseja substituí-la?'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('CANCELAR'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('SUBSTITUIR'),
            ),
          ],
        ),
      );
      if (!mounted || overwrite != true) return;
    }
    _savedPlaylists[name] =
        _tracks.map((t) => Track.fromJson(t.toJson())).toList();
    await _persistSavedPlaylists();
    await _cleanOrphanFiles();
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
                                await _persistSavedPlaylists();
                                await _cleanOrphanFiles();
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
    await _runBusy(() async {
      await _stop();
      final restored = _savedPlaylists[name]!;
      for (final track in restored) {
        // Não descarta referências quando o arquivo estiver indisponível.
        // A recuperação será tentada novamente quando a faixa for reproduzida.
        await _ensureLocalFile(track);
      }
      if (!mounted) return;
      setState(() {
        _tracks
          ..clear()
          ..addAll(restored);
        _shuffleBag.clear();
        _playHistory.clear();
        _historyCursor = -1;
        _selected = -1;
        _playing = -1;
        _priority.clear();
      });
      await _persistPlayerState();
      _snack('Playlist "$name" aberta (${restored.length} músicas).');
    });
  }

  Future<void> _sort(int Function(Track, Track) compare) async {
    Track? at(int index) =>
        index >= 0 && index < _tracks.length ? _tracks[index] : null;

    final current = at(_playing);
    final selected = at(_selected);
    final queue = _priority
        .where((index) => index >= 0 && index < _tracks.length)
        .map((index) => _tracks[index])
        .toList();

    setState(() {
      _tracks.sort(compare);
      _playing = current == null ? -1 : _tracks.indexOf(current);
      _selected = selected == null ? -1 : _tracks.indexOf(selected);
      _priority
        ..clear()
        ..addAll(queue.map(_tracks.indexOf).where((index) => index >= 0));
    });
    await _persistPlayerState();
  }

  Future<void> _sortByName() => _sort(
        (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
      );

  Future<void> _sortByFolder() => _sort((a, b) {
        final folder = a.folder.toLowerCase().compareTo(b.folder.toLowerCase());
        return folder != 0
            ? folder
            : a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });

  String _togglePriority(int index, {bool showMessage = true}) {
    final added = !_priority.contains(index);
    setState(() {
      if (!added) {
        _priority.remove(index);
      } else {
        _priority.add(index);
      }
    });
    unawaited(_prefs?.setString('wlp_priority', jsonEncode(_priority)));
    final message = added
        ? 'Prioridade adicionada: ${_tracks[index].name}'
        : 'Prioridade removida: ${_tracks[index].name}';
    if (showMessage) _snack(message);
    return message;
  }

  Future<void> _searchMusic() async {
    if (_tracks.isEmpty) {
      _snack('Adicione músicas à playlist antes de pesquisar.');
      return;
    }

    final selectedTrack = await showDialog<int?>(
      context: context,
      builder: (_) => _MusicSearchDialog(
        tracks: _tracks,
        onPriority: (index) => _togglePriority(index, showMessage: false),
      ),
    );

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
                    '• SORT POR NOME: organiza as músicas em ordem alfabética.',
                    '• SORT POR PASTA: organiza primeiro pela pasta e depois pelo nome.',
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
    if (!_ready || _busy) {
      _snack('Aguarde a operação atual terminar para abrir o equalizador.');
      return;
    }
    setState(() => _busy = true);

    try {
      // O just_audio cria a sessão Android ao carregar uma faixa. Se ainda
      // não houver sessão ativa (por exemplo, após restaurar a playlist),
      // carregamos uma faixa sem iniciar a reprodução.
      if (_audio.processingState == ProcessingState.idle) {
        var loaded = false;
        for (final track in _tracks) {
          if (!await _ensureLocalFile(track)) continue;
          try {
            await _audio.setAudioSource(
              AudioSource.uri(
                Uri.file(track.localPath),
                tag: MediaItem(
                  id: track.uri.isNotEmpty ? track.uri : track.localPath,
                  title: track.name,
                  album: track.folder.isEmpty ? 'WLP Music' : track.folder,
                  artist: 'WLP Music',
                ),
              ),
            );
            await _audio.stop();
            loaded = true;
            break;
          } catch (_) {
            continue;
          }
        }
        if (!loaded) {
          setState(() => _busy = false);
          _snack(
            'Não foi possível inicializar o equalizador com as músicas desta playlist.',
          );
          return;
        }
      }

      final parameters = await _equalizer.parameters;
      if (parameters.bands.isEmpty) {
        setState(() => _busy = false);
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
      setState(() => _busy = false);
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
                                if (dialogContext.mounted) {
                                  setDialogState(() {});
                                }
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
                            if (dialogContext.mounted) setDialogState(() {});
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
                                      band.setGain(gain).then((_) {
                                        if (dialogContext.mounted) {
                                          setDialogState(() {});
                                        }
                                      }),
                                    );
                                  },
                                  onChangeEnd: (_) {
                                    unawaited(_persistEqualizerSettings());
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
                      if (dialogContext.mounted) setDialogState(() {});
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
      if (mounted && _busy) setState(() => _busy = false);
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
                  child: StreamBuilder<Duration>(
                    stream: _audio.positionStream,
                    initialData: _position,
                    builder: (context, snapshot) {
                      final position = snapshot.data ?? Duration.zero;
                      final maxMs = _duration.inMilliseconds.toDouble();
                      final positionMs = position.inMilliseconds
                          .toDouble()
                          .clamp(0.0, maxMs > 0 ? maxMs : 1.0);

                      return Column(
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
                                '${_time(position)} / ${_time(_duration)}',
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
                            _SeekSlider(
                              maxMs: maxMs,
                              positionMs: positionMs,
                              onSeek: (value) => _audio.seek(
                                Duration(milliseconds: value.round()),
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
                      );
                    },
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
                        child: _VolumeSlider(
                          value: _volume,
                          onChanged: (value) {
                            _volume = value;
                            unawaited(_audio.setVolume(value));
                          },
                          onChangeEnd: (value) {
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
                      setState(() {
                        _shuffle = !_shuffle;
                        _shuffleBag.clear();
                        if (_shuffle) _rebuildShuffleBag();
                      });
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
                            onTapDown: (_) {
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
                  _bottomButton('SORT POR\nNOME', _sortByName),
                  _bottomButton('SORT POR\nPASTA', _sortByFolder),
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

class _SavePlaylistDialog extends StatefulWidget {
  const _SavePlaylistDialog();

  @override
  State<_SavePlaylistDialog> createState() => _SavePlaylistDialogState();
}

class _SavePlaylistDialogState extends State<_SavePlaylistDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        backgroundColor: const Color(0xFF252536),
        title: const Text('Salvar playlist'),
        content: TextField(
          controller: _controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Nome da playlist'),
          onSubmitted: (_) => Navigator.pop(context, _controller.text.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('CANCELAR'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, _controller.text.trim()),
            child: const Text('SALVAR'),
          ),
        ],
      );
}
