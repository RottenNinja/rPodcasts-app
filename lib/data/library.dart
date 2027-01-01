// The library in memory: filters, playlists and offline play-state changes.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../filter/filter.dart';
import 'db.dart';
import 'models.dart';

/// Which of a playlist's episodes count: all of them, those downloaded here, or those still to stream.
enum OnDevice { any, downloaded, notDownloaded }

class Library extends ChangeNotifier {
  Library(this.db);
  final LocalDb db;

  Map<int, Channel> channels = {};

  List<String> get allTags => {for (final c in channels.values) ...c.tags}.toList()..sort();
  List<Episode> episodes = [];
  Map<int, Episode> byId = {};
  Map<int, Play> plays = {};
  List<Playlist> playlists = [];
  Map<int, Map<int, double>> manual = {};
  Map<int, String> downloaded = {};

  /// Whether each downloaded file holds a picture, where that was recorded.
  Map<int, bool> downloadedVideo = {};
  Prefs prefs = Prefs({});
  DeviceSettings device = DeviceSettings({});

  /// The server's default video qualities, which a podcast left on Default follows.
  String serverQuality = '', serverDownloadQuality = '';

  late FilterEnv env;
  bool _countedUseDownloaded = false;
  List<FilterItem> _items = [];
  Map<int, int> _index = {};

  /// Called after a play changes locally, so sync can push it soon.
  VoidCallback? onLocalChange;

  /// Reads everything before swapping any of it in, so no frame sees episodes without their filter view.
  Future<void> load() async {
    final channels = {for (final c in await db.channels()) c.id: c};
    final episodes = await db.episodes();
    final plays = {for (final p in await db.plays()) p.episode: p};
    for (final (_, c) in await db.pending()) {
      plays.putIfAbsent(c.episode, () => Play(c.episode)).apply(c);
    }
    final playlists = await db.playlists();
    final manual = await db.playlistItems();
    final rows = await db.downloads();
    final downloaded = {for (final r in rows) r['episode'] as int: r['path'] as String};
    final downloadedVideo = videoKinds(rows);
    final prefs = Prefs(await db.getJson('prefs') ?? {});
    final serverQuality = await db.get('server_quality') ?? '';
    final serverDownloadQuality = await db.get('server_download_quality') ?? '';
    // Falls back once to the copy the server used to send.
    final device = DeviceSettings(await db.getJson('device_settings') ?? ((await db.getJson('device'))?['settings'] as Map?)?.cast<String, dynamic>() ?? {});
    this.channels = channels;
    this.episodes = episodes;
    this.plays = plays;
    this.playlists = playlists;
    this.manual = manual;
    this.downloaded = downloaded;
    this.downloadedVideo = downloadedVideo;
    this.prefs = prefs;
    this.device = device;
    this.serverQuality = serverQuality;
    this.serverDownloadQuality = serverDownloadQuality;
    _rebuild();
  }

  Future<void> saveDevice(DeviceSettings d) async {
    device = d;
    await db.put('device_settings', jsonEncode(d.json));
    notifyListeners();
  }

  Future<void> saveServerQualities(String stream, String download) async {
    if (stream == serverQuality && download == serverDownloadQuality) return;
    serverQuality = stream;
    serverDownloadQuality = download;
    await db.put('server_quality', stream);
    await db.put('server_download_quality', download);
    notifyListeners();
  }

  static Map<int, bool> videoKinds(List<Map<String, Object?>> downloads) => {
    for (final r in downloads)
      if (r['video'] != null) r['episode'] as int: r['video'] == 1,
  };

  /// What the episode shows as: the downloaded file's kind, else the stream's.
  bool isVideo(Episode e) => downloadedVideo[e.id] ?? streamsVideo(e);

  /// A video streamed at audio only plays as audio.
  bool streamsVideo(Episode e) => e.media == 'video' && _streamQuality(e) != 'audio';

  /// Whether a download started now would hold a picture.
  bool downloadsVideo(Episode e) {
    if (e.media != 'video') return false;
    final own = channelOf(e)?.downloadQuality ?? '';
    final q = own.isNotEmpty ? own : (serverDownloadQuality.isNotEmpty ? serverDownloadQuality : _streamQuality(e));
    return q != 'audio';
  }

  String _streamQuality(Episode e) {
    final q = channelOf(e)?.quality ?? '';
    return q.isEmpty ? serverQuality : q;
  }

  /// Why this device can't download a playlist: downloading would change which episodes it holds.
  String? downloadError(String filter) {
    final r = parseFilter(filter, env.copyWith(forbidDownloaded: true));
    if (r.error != null) return r.error!.msg;
    if (r.filter!.usesPlaylist && _countedUseDownloaded) return r"it uses $playlist, and another playlist uses $downloaded";
    return null;
  }

  bool usesDownloaded(String filter) => parseFilter(filter, env).filter?.usesDownloaded ?? false;

  Play play(int id) => plays[id] ?? Play(id);
  Channel? channelOf(Episode e) => channels[e.channelId];

  List<FilterOption> _unique(List<FilterOption> opts) {
    final count = <String, int>{};
    for (final o in opts) {
      count.update(o.label.toLowerCase(), (n) => n + 1, ifAbsent: () => 1);
    }
    final seen = <String, int>{};
    final out = <FilterOption>[];
    for (final o in opts) {
      final k = o.label.toLowerCase();
      final n = seen.update(k, (n) => n + 1, ifAbsent: () => 1);
      out.add(count[k]! > 1 && n > 1 ? FilterOption(o.id, '${o.label} ($n)') : o);
    }
    return out;
  }

  void _rebuild() {
    episodes.sort((a, b) => b.publishedUnix != a.publishedUnix ? b.publishedUnix.compareTo(a.publishedUnix) : b.id.compareTo(a.id));
    byId = {for (final e in episodes) e.id: e};
    _index = {for (var i = 0; i < episodes.length; i++) episodes[i].id: i};
    playlists.sort((a, b) => a.pos != b.pos ? a.pos.compareTo(b.pos) : a.id.compareTo(b.id));
    final chs = channels.values.toList()..sort((a, b) => a.title.toLowerCase().compareTo(b.title.toLowerCase()));
    env = FilterEnv(now: DateTime.now(), channels: _unique([for (final c in chs) FilterOption('${c.id}', c.title)]));
    _items = [for (final e in episodes) _item(e)];
    _countedUseDownloaded = false;
    // $playlist counts the listener's own playlists that don't use it themselves.
    for (final p in playlists) {
      final f = parseFilter(p.filter, env).filter;
      if (p.builtin.isNotEmpty || f == null || f.usesPlaylist) continue;
      if (f.usesDownloaded) _countedUseDownloaded = true;
      for (final it in _items) {
        if (f.match(it)) it.inPlaylist = true;
      }
    }
    notifyListeners();
  }

  FilterItem _item(Episode e) {
    final ch = channels[e.channelId];
    final p = play(e.id);
    return FilterItem(
      title: e.title,
      channel: '${e.channelId}',
      channelName: ch?.title ?? '',
      length: e.duration,
      published: e.publishedUnix,
      media: e.media,
      season: e.season,
      number: e.number,
      type: e.type,
      position: p.position,
      played: p.played,
      starred: p.starred,
      downloaded: downloaded.containsKey(e.id),
      tags: ch?.tags ?? const [],
    );
  }

  /// Refreshes one episode's filter view after its play changed, without rebuilding everything.
  void _refreshItem(int id) {
    final i = _index[id];
    if (i == null) return;
    final pl = _items[i].inPlaylist;
    _items[i] = _item(episodes[i])..inPlaylist = pl;
  }

  ParseResult parse(String text) => parseFilter(text, env.copyWith());

  List<Episode> match(Filter f) => [
    for (var i = 0; i < episodes.length; i++)
      if (f.match(_items[i])) episodes[i],
  ];

  /// An episode's place in a playlist's shuffle; the server's library.go has the same sum.
  static int shuffleKey(int seed, int id) {
    var h = 0;
    for (final n in [id, seed]) {
      for (var s = 0; s < 32; s += 8) {
        h = (h + ((n >> s) & 0xff)) & 0xffffffff;
        h = (h + (h << 10)) & 0xffffffff;
        h ^= h >> 6;
      }
    }
    h = (h + (h << 3)) & 0xffffffff;
    h ^= h >> 11;
    return (h + (h << 15)) & 0xffffffff;
  }

  /// [seed] fixes the shuffle order, so it only changes when the seed does.
  void sortEpisodes(List<Episode> list, String how, [Map<int, double>? order, int seed = 0]) {
    if (how == 'shuffle') {
      final keys = {for (final e in list) e.id: shuffleKey(seed, e.id)};
      list.sort((a, b) => keys[a.id] != keys[b.id] ? keys[a.id]!.compareTo(keys[b.id]!) : a.id.compareTo(b.id));
      return;
    }
    int cmp(Episode a, Episode b) {
      switch (how) {
        case 'oldest':
          return a.publishedUnix.compareTo(b.publishedUnix);
        case 'shortest':
          return a.duration.compareTo(b.duration);
        case 'longest':
          return b.duration.compareTo(a.duration);
        case 'manual':
          final pa = order?[a.id], pb = order?[b.id];
          if (pa != null && pb != null) return pa.compareTo(pb);
          if ((pa == null) != (pb == null)) return pa != null ? -1 : 1;
          return a.publishedUnix.compareTo(b.publishedUnix);
      }
      return b.publishedUnix.compareTo(a.publishedUnix);
    }

    mergeSort(list, compare: cmp);
  }

  /// A playlist's episodes in its show order, or the filter error.
  (List<Episode>, FilterError?) playlistEpisodes(Playlist p) {
    final r = parseFilter(p.filter, env);
    if (r.error != null) return (const [], r.error);
    final list = match(r.filter!);
    sortEpisodes(list, p.sort, manual[p.id], p.seed);
    return (list, null);
  }

  int notDone(List<Episode> list) => list.where((e) => !play(e.id).played).length;

  /// Whether an episode is one [only] keeps.
  bool keeps(OnDevice only, Episode e) => switch (only) {
    OnDevice.any => true,
    OnDevice.downloaded => downloaded.containsKey(e.id),
    OnDevice.notDownloaded => !downloaded.containsKey(e.id),
  };

  /// Where a play started from a playlist came from, which also says which of its episodes follow.
  static String playlistFrom(int id, OnDevice only) => only == OnDevice.any ? 'playlist:$id' : 'playlist:$id:${only.name}';

  (Playlist, OnDevice)? _playlistOf(String from) {
    final parts = from.split(':');
    if (parts.length < 2 || parts.length > 3 || parts[0] != 'playlist') return null;
    final id = int.tryParse(parts[1]);
    final p = playlists.where((x) => x.id == id).firstOrNull;
    if (p == null) return null;
    return (p, parts.length == 3 ? OnDevice.values.firstWhere((o) => o.name == parts[2], orElse: () => OnDevice.any) : OnDevice.any);
  }

  /// Whether the next episode starts by itself: only from a playlist ("playlist:ID") that is set to.
  bool autoplays(String from) => _playlistOf(from)?.$1.autoplay ?? false;

  /// The next unplayed episode of the playlist this one was started from, among those it was opened with; nothing follows outside a playlist.
  Episode? nextAfter(String from, int id) {
    final pick = _playlistOf(from);
    if (pick == null) return null;
    final (p, only) = pick;
    var seen = false;
    for (final e in playlistEpisodes(p).$1) {
      if (seen && e.id != id && !play(e.id).played && keeps(only, e)) return e;
      if (e.id == id) seen = true;
    }
    return null;
  }

  Episode? startOf(List<Episode> list) => list.where((e) => !play(e.id).played).firstOrNull;

  int unplayed(int channelId) => episodes.where((e) => e.channelId == channelId && !play(e.id).played).length;

  /// Every local change goes to the database, the pending list for sync, and the filter view.
  Future<void> change(PlayChange c) async {
    final p = plays.putIfAbsent(c.episode, () => Play(c.episode));
    if (!p.apply(c)) return;
    await db.savePlay(p);
    await db.addPending(c);
    _refreshItem(c.episode);
    notifyListeners();
    onLocalChange?.call();
  }

  int _now() => DateTime.now().millisecondsSinceEpoch;

  Future<void> mark(int id, String field, bool value) => change(PlayChange(episode: id, field: field, value: value, at: _now()));

  Future<void> markMany(Iterable<int> ids, String field, bool value) async {
    for (final id in ids) {
      await mark(id, field, value);
    }
  }

  Future<void> setPosition(int id, int pos) => change(PlayChange(episode: id, field: 'position', position: pos, at: _now()));

  Future<void> markOlderPlayed(Episode e) => markMany(
    [
      for (final x in episodes)
        if (x.channelId == e.channelId && x.publishedUnix < e.publishedUnix) x.id,
    ],
    'played',
    true,
  );

  /// Keeps a speed the server has saved for a podcast, so it applies here before the next sync brings it.
  Future<void> setChannelSpeed(int id, int speed) async {
    final c = channels[id];
    if (c == null) return;
    final updated = Channel({...c.json, 'speed': speed});
    channels[id] = updated;
    await db.saveChannel(updated);
    notifyListeners();
  }

  void setDownloaded(Map<int, String> d, Map<int, bool> video) {
    downloaded = d;
    downloadedVideo = video;
    _rebuild();
  }

  Future<void> reload() async {
    await load();
  }
}
