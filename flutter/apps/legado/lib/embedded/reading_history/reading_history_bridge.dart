import 'dart:async';

import 'package:flutter/services.dart';

class ReadingHistoryRow {
  ReadingHistoryRow(Map value)
    : key = value['key'] as String,
      name = value['name'] as String,
      author = value['author'] as String,
      combined = value['combined'] as bool,
      legacyAuthors = (value['authors'] as List)
          .map((v) => v as String)
          .toList(growable: false),
      chapter = value['chapter'] as String?,
      readTime = value['readTime'] as String,
      date = value['date'] as String;
  final String key, name, author, readTime, date;
  final bool combined;
  final List<String> legacyAuthors;
  final String? chapter;
}

class ReadingHistoryConfirmation {
  ReadingHistoryConfirmation(Map value)
    : name = value['name'] as String?,
      author = value['author'] as String?,
      remove = value['remove'] as String?,
      choose = value['choose'] as bool;
  final String? name, author, remove;
  final bool choose;

  @override
  bool operator ==(Object other) =>
      other is ReadingHistoryConfirmation &&
      other.name == name &&
      other.author == author &&
      other.remove == remove &&
      other.choose == choose;

  @override
  int get hashCode => Object.hash(name, author, remove, choose);
}

class ReadingHistoryPreferences {
  ReadingHistoryPreferences(Map value)
    : enabled = value['enabled'] as bool,
      simple = value['simple'] as bool,
      days = value['days'] as bool,
      seconds = value['seconds'] as bool,
      fixed = value['fixed'] as bool,
      sort = value['sort'] as int,
      fallback = value['fallback'] as String?;
  final bool enabled, simple, days, seconds, fixed;
  final int sort;
  final String? fallback;
}

class ReadingHistorySnapshot {
  ReadingHistorySnapshot(Object? value) {
    if (value is! Map) throw const FormatException('reading_history_snapshot');
    raw = Map<String, Object?>.from(value);
    generation = value['generation'] as int;
    revision = value['revision'] as int;
    ready = value['ready'] as bool;
    loading = value['loading'] as bool;
    busy = value['busy'] as bool;
    preferencesDirty = value['preferencesDirty'] as bool;
    error = value['error'] as String?;
    query = value['query'] as String;
    confirmation = value['confirmation'] == null
        ? null
        : ReadingHistoryConfirmation(value['confirmation'] as Map);
    preferences = ReadingHistoryPreferences(value['preferences'] as Map);
    count = value['count'] as int;
    total = value['total'] as String;
    top = (value['top'] as List)
        .map((v) => ReadingHistoryRow(v as Map))
        .toList(growable: false);
    rows = (value['rows'] as List)
        .map((v) => ReadingHistoryRow(v as Map))
        .toList(growable: false);
    if (rows.map((r) => r.key).toSet().length != rows.length) {
      throw const FormatException('reading_history_identity');
    }
  }
  late final Map<String, Object?> raw;
  late final int generation, revision, count;
  late final bool ready, loading, busy, preferencesDirty;
  late final String query, total;
  late final String? error;
  late final ReadingHistoryConfirmation? confirmation;
  late final ReadingHistoryPreferences preferences;
  late final List<ReadingHistoryRow> top, rows;
}

class ReadingHistoryBridge {
  ReadingHistoryBridge({
    this.channel = const MethodChannel('legado/reading_history'),
    this.events = const EventChannel('legado/reading_history/state'),
  });
  final MethodChannel channel;
  final EventChannel events;
  final snapshots = StreamController<ReadingHistorySnapshot>.broadcast();
  ReadingHistorySnapshot? latest;
  StreamSubscription<Object?>? _events;
  final _retired = <int>{};
  bool _closed = false;
  Future<void> _queue = Future.value();

  void accept(Object? value) {
    if (_closed) return;
    final next = ReadingHistorySnapshot(value);
    if (_retired.contains(next.generation) ||
        (latest?.generation == next.generation &&
            next.revision <= latest!.revision)) {
      return;
    }
    if (latest != null && latest!.generation != next.generation) {
      _retired.add(latest!.generation);
    }
    latest = next;
    snapshots.add(next);
  }

  Future<void> start() async {
    _events ??= events.receiveBroadcastStream().listen(
      (v) {
        try {
          accept(v);
        } catch (e, s) {
          if (!_closed) snapshots.addError(e, s);
        }
      },
      onError: (Object e, StackTrace s) {
        if (!_closed) snapshots.addError(e, s);
      },
    );
    accept(await channel.invokeMethod<Object?>('snapshot'));
  }

  Future<void> command(String op, [Map<String, Object?> args = const {}]) {
    final generation = latest?.generation;
    final values = Map<String, Object?>.unmodifiable({
      ...args,
      'op': op,
      'generation': generation,
    });
    final next = _queue.then((_) async {
      if (_closed || generation == null || latest?.generation != generation) {
        throw StateError('reading_history_retired');
      }
      final reply = ReadingHistorySnapshot(
        await channel.invokeMethod<Object?>('command', values),
      );
      if (_closed ||
          reply.generation != generation ||
          latest?.generation != generation) {
        throw StateError('reading_history_retired');
      }
      accept(reply.raw);
    });
    _queue = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  /// Returns PNG bytes for the rendered cover, or null when the native side
  /// has no image (placeholder) yet.
  Future<Uint8List?> cover(String key, int width, int height) async {
    final result = await channel.invokeMethod<Object?>('cover', {
      'key': key,
      'width': width,
      'height': height,
    });
    return result == null ? null : result as Uint8List;
  }

  Future<void> close() async {
    _closed = true;
    await _events?.cancel();
    await snapshots.close();
  }
}
