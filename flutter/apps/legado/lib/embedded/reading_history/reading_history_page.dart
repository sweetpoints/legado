import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/generated/app_localizations.dart';
import 'reading_history_bridge.dart';

class ReadingHistoryPage extends StatefulWidget {
  const ReadingHistoryPage({super.key, this.bridge});

  final ReadingHistoryBridge? bridge;

  @override
  State<ReadingHistoryPage> createState() => _ReadingHistoryPageState();
}

class _HistoryDialogModel {
  const _HistoryDialogModel({this.confirmation, this.error, this.busy = false});

  final ReadingHistoryConfirmation? confirmation;
  final String? error;
  final bool busy;
}

class _ReadingHistoryPageState extends State<ReadingHistoryPage> {
  late final ReadingHistoryBridge bridge =
      widget.bridge ?? ReadingHistoryBridge();
  StreamSubscription<ReadingHistorySnapshot>? subscription;
  ReadingHistorySnapshot? state;
  bool failed = false, bootstrapFailed = false, connecting = false;
  final query = TextEditingController();
  bool querySynced = false;
  String? lastSentQuery;
  final coverCache = <String, Future<Uint8List?>>{};
  final dialogModel = ValueNotifier<_HistoryDialogModel>(
    const _HistoryDialogModel(),
  );
  bool confirmationPending = false, confirmationOpen = false;
  bool errorPending = false, errorOpen = false;

  @override
  void initState() {
    super.initState();
    subscription = bridge.snapshots.stream.listen(
      accept,
      onError: (Object _) {
        if (!mounted) return;
        setState(() {
          failed = true;
          if (state == null) bootstrapFailed = true;
        });
      },
    );
    unawaited(connect());
  }

  Future<void> connect() async {
    if (connecting) return;
    setState(() {
      connecting = true;
      bootstrapFailed = false;
      failed = false;
    });
    try {
      // Bootstrap has no generation yet: reconnect by snapshot, never by a
      // generation-bound native command. Keep first-pending distinct from error.
      await bridge.start();
    } catch (_) {
      if (mounted) {
        setState(() {
          failed = true;
          bootstrapFailed = state == null;
        });
      }
    } finally {
      if (mounted) setState(() => connecting = false);
    }
  }

  void accept(ReadingHistorySnapshot next) {
    if (!mounted) return;
    setState(() {
      if (state == null || bootstrapFailed) failed = false;
      bootstrapFailed = false;
      state = next;
    });
    _syncQuery(next);
    dialogModel.value = _HistoryDialogModel(
      confirmation: next.confirmation,
      error: next.error,
      busy: next.busy,
    );
    _syncDialogs(next);
  }

  void _syncQuery(ReadingHistorySnapshot next) {
    if (!querySynced) {
      if (next.ready) {
        querySynced = true;
        lastSentQuery = next.query;
        query.text = next.query;
      }
      return;
    }
    if (next.query != lastSentQuery) {
      lastSentQuery = next.query;
      query.text = next.query;
      query.selection = TextSelection.collapsed(offset: query.text.length);
    }
  }

  void _syncDialogs(ReadingHistorySnapshot next) {
    if (next.confirmation == null) {
      confirmationPending = false;
      if (confirmationOpen) {
        confirmationOpen = false;
        Navigator.of(context).pop();
      }
    } else if (!confirmationOpen && !confirmationPending) {
      confirmationPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !confirmationPending || state?.confirmation == null) {
          return;
        }
        confirmationPending = false;
        confirmationOpen = true;
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) unawaited(_command('dismiss'));
            },
            child: _ConfirmationDialog(
              model: dialogModel,
              rowFor: _confirmationRow,
              onConfirm: () => unawaited(_command('confirm')),
              onDismiss: () => unawaited(_command('dismiss')),
              onChooseAuthor: () => unawaited(_command('chooseAuthor')),
              onRemoveAuthor: (author) =>
                  unawaited(_command('removeAuthor', {'author': author})),
            ),
          ),
        );
      });
    }
    if (next.error == null) {
      errorPending = false;
      if (errorOpen) {
        errorOpen = false;
        Navigator.of(context).pop();
      }
    } else if (!errorOpen && !errorPending) {
      errorPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !errorPending || state?.error == null) return;
        errorPending = false;
        errorOpen = true;
        showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (dialogContext) => PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) unawaited(_command('dismissError'));
            },
            child: _ErrorDialog(
              model: dialogModel,
              onRetry: () {
                unawaited(_command('dismissError'));
                unawaited(_command('retry'));
              },
              onDismiss: () => unawaited(_command('dismissError')),
            ),
          ),
        );
      });
    }
  }

  ReadingHistoryRow? _confirmationRow(ReadingHistoryConfirmation confirmation) {
    final name = confirmation.name;
    if (name == null) return null;
    final key = '${name.length}:$name${confirmation.author ?? ''}';
    for (final row in state?.rows ?? const <ReadingHistoryRow>[]) {
      if (row.key == key) return row;
    }
    return null;
  }

  Future<void> _command(
    String op, [
    Map<String, Object?> args = const {},
  ]) async {
    try {
      if (op == 'back' && bridge.latest == null) {
        await const MethodChannel('legado/embedded_ui')
            .invokeMethod<void>('navigation.close');
      } else {
        await bridge.command(op, args);
      }
    } catch (_) {
      if (mounted) setState(() => failed = true);
    }
  }

  Widget tag(String id, Widget child) =>
      Semantics(identifier: 'reading-history-$id', child: child);

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    final s = state;
    final prefs = s?.preferences;
    final enabled = (s?.ready ?? false) && !(s?.busy ?? false);
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_command('back'));
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(l.readingHistoryTitle),
          leading: tag(
            'back',
            IconButton(
              icon: const Icon(Icons.arrow_back),
              onPressed: () => unawaited(_command('back')),
            ),
          ),
          actions: [
            tag(
              'sort',
              PopupMenuButton<int>(
                icon: const Icon(Icons.sort),
                tooltip: l.readingHistorySort,
                onSelected: (index) => unawaited(_preference('Sort', index)),
                itemBuilder: (_) => [
                  for (var index = 0; index < 3; index++)
                    PopupMenuItem<int>(
                      value: index,
                      child: tag(
                        'sort-$index',
                        Row(
                          children: [
                            Icon(
                              (prefs?.sort ?? -1) == index
                                  ? Icons.radio_button_checked
                                  : Icons.radio_button_unchecked,
                              size: 20,
                            ),
                            const SizedBox(width: 12),
                            Flexible(child: Text(_sortLabel(l, index))),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            tag(
              'menu',
              PopupMenuButton<String>(
                icon: const Icon(Icons.more_vert),
                tooltip: l.readingHistoryMenu,
                onSelected: (value) {
                  if (value == 'clear') {
                    unawaited(_command('clear'));
                    return;
                  }
                  if (prefs == null) return;
                  final current = switch (value) {
                    'Enabled' => prefs.enabled,
                    'Simple' => prefs.simple,
                    'Days' => prefs.days,
                    'Seconds' => prefs.seconds,
                    _ => prefs.fixed,
                  };
                  unawaited(_preference(value, !current));
                },
                itemBuilder: (_) => [
                  for (final entry in _menuEntries(l, prefs))
                    PopupMenuItem<String>(
                      value: entry.$1,
                      child: tag(
                        'pref-${entry.$1}',
                        Row(
                          children: [
                            Icon(
                              entry.$3
                                  ? Icons.check_box
                                  : Icons.check_box_outline_blank,
                              size: 20,
                            ),
                            const SizedBox(width: 12),
                            Flexible(child: Text(entry.$2)),
                          ],
                        ),
                      ),
                    ),
                  PopupMenuItem<String>(
                    value: 'clear',
                    child: tag('clear-menu', Text(l.readingHistoryClear)),
                  ),
                ],
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              tag(
                'search',
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: TextField(
                    controller: query,
                    enabled: s?.ready ?? false,
                    maxLines: 1,
                    textInputAction: TextInputAction.search,
                    onSubmitted: (_) => FocusScope.of(context).unfocus(),
                    onChanged: (value) {
                      lastSentQuery = value;
                      unawaited(_command('query', {'query': value}));
                    },
                    decoration: InputDecoration(
                      labelText: l.readingHistorySearch,
                      isDense: true,
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ),
              if ((s == null && !bootstrapFailed) ||
                  (s != null && (s.loading || s.busy)))
                const LinearProgressIndicator(),
              if (failed && s == null)
                tag('bridge-error', Text(l.readingHistoryLoadError)),
              if (s == null && bootstrapFailed)
                tag(
                  'bridge-retry',
                  TextButton(
                    onPressed: connecting ? null : () => unawaited(connect()),
                    child: Text(l.retry),
                  ),
                ),
              if (s != null) Expanded(child: _content(s, prefs!, enabled)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _content(
    ReadingHistorySnapshot s,
    ReadingHistoryPreferences prefs,
    bool enabled,
  ) {
    return Column(
      children: [
        if (prefs.simple) _compactSummary(s, enabled),
        if (!prefs.simple && prefs.fixed) _summaryCard(s),
        Expanded(
          child: tag(
            'list',
            ListView(
              padding: const EdgeInsets.only(bottom: 16),
              children: [
                if (!prefs.simple && !prefs.fixed) _summaryCard(s),
                if (s.rows.isEmpty && !s.loading)
                  tag(
                    'empty',
                    Padding(
                      padding: const EdgeInsets.all(24),
                      child: Text(
                        AppLocalizations.of(context).readingHistoryEmpty,
                      ),
                    ),
                  ),
                for (final row in s.rows)
                  SizedBox(
                    key: ValueKey(row.key),
                    child: _rowWidget(row, prefs, enabled),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _compactSummary(ReadingHistorySnapshot s, bool enabled) {
    final l = AppLocalizations.of(context);
    return tag(
      'compact-summary',
      Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(l.readingHistoryTotalTime),
                  tag('total', Text(s.total)),
                ],
              ),
            ),
            tag(
              'clear',
              TextButton(
                onPressed: enabled ? () => unawaited(_command('clear')) : null,
                child: Text(l.readingHistoryClear),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _summaryCard(ReadingHistorySnapshot s) {
    final l = AppLocalizations.of(context);
    return tag(
      'summary',
      Container(
        margin: const EdgeInsets.all(16),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 2)],
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l.readingHistoryAchievement,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  tag(
                    'count',
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        l.readingHistoryBookCount(s.count),
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                    ),
                  ),
                  tag(
                    'total',
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        l.readingHistoryTotalDuration(s.total),
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(left: 8),
              child: SizedBox(
                width: 112,
                height: 108,
                child: Stack(
                  children: [
                    for (final slot in const [
                      (index: 2, width: 60.0, x: 46.0, y: 8.0, rotation: 8.0),
                      (index: 1, width: 54.0, x: 28.0, y: 20.0, rotation: -3.0),
                      (index: 0, width: 48.0, x: 4.0, y: 30.0, rotation: -10.0),
                    ])
                      if (s.top.length > slot.index)
                        Positioned(
                          left: slot.x,
                          top: slot.y,
                          child: Transform.rotate(
                            angle: slot.rotation * math.pi / 180,
                            child: _Cover(
                              bridge: bridge,
                              coverKey: s.top[slot.index].key,
                              cache: coverCache,
                              tag:
                                  'reading-history-summary-cover-${slot.index}',
                              width: slot.width,
                              height: slot.width * 4 / 3,
                            ),
                          ),
                        ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _rowWidget(
    ReadingHistoryRow row,
    ReadingHistoryPreferences prefs,
    bool enabled,
  ) {
    final l = AppLocalizations.of(context);
    final author = row.combined
        ? l.readingHistoryLegacyAuthors(row.author)
        : row.author.isEmpty
        ? l.readingHistoryNoAuthor
        : row.author;
    return tag(
      'row-${row.key}',
      GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          if (enabled) unawaited(_command('open', {'key': row.key}));
        },
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (!prefs.simple)
                Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: _Cover(
                    bridge: bridge,
                    coverKey: row.key,
                    cache: coverCache,
                    tag: 'reading-history-cover-${row.key}',
                    width: 48,
                    height: 64,
                  ),
                ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    tag(
                      'title-${row.key}',
                      Text(
                        row.name,
                        style: Theme.of(context).textTheme.titleMedium,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    tag(
                      'author-${row.key}',
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          prefs.simple
                              ? l.readingHistoryAuthor(author)
                              : author,
                          style: Theme.of(context).textTheme.bodySmall,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ),
                    if (!prefs.simple)
                      tag(
                        'chapter-${row.key}',
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            row.chapter ?? l.readingHistoryNoChapter,
                            style: Theme.of(context).textTheme.bodySmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    tag(
                      'time-${row.key}',
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          row.readTime,
                          style: Theme.of(context).textTheme.labelLarge,
                        ),
                      ),
                    ),
                    tag(
                      'date-${row.key}',
                      Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          row.date,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              tag(
                'delete-${row.key}',
                IconButton(
                  onPressed: enabled
                      ? () => unawaited(_command('delete', {'key': row.key}))
                      : null,
                  icon: const Icon(Icons.delete_outline),
                  tooltip: l.delete,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _sortLabel(AppLocalizations l, int index) => switch (index) {
    0 => l.readingHistorySortByName,
    1 => l.readingHistorySortByDuration,
    _ => l.readingHistorySortByLastRead,
  };

  List<(String, String, bool)> _menuEntries(
    AppLocalizations l,
    ReadingHistoryPreferences? prefs,
  ) => [
    ('Enabled', l.readingHistoryEnableRecord, prefs?.enabled ?? false),
    ('Simple', l.readingHistorySimpleLayout, prefs?.simple ?? false),
    ('Days', l.readingHistoryUseDays, prefs?.days ?? false),
    ('Seconds', l.readingHistoryShowSeconds, prefs?.seconds ?? false),
    ('Fixed', l.readingHistoryFixedCard, prefs?.fixed ?? false),
  ];

  Future<void> _preference(String field, Object value) =>
      _command('preference', {'field': field, 'value': value});

  @override
  void dispose() {
    unawaited(subscription?.cancel());
    unawaited(bridge.close());
    dialogModel.dispose();
    query.dispose();
    super.dispose();
  }
}

class _ConfirmationDialog extends StatelessWidget {
  const _ConfirmationDialog({
    required this.model,
    required this.rowFor,
    required this.onConfirm,
    required this.onDismiss,
    required this.onChooseAuthor,
    required this.onRemoveAuthor,
  });

  final ValueListenable<_HistoryDialogModel> model;
  final ReadingHistoryRow? Function(ReadingHistoryConfirmation) rowFor;
  final VoidCallback onConfirm, onDismiss, onChooseAuthor;
  final ValueChanged<String> onRemoveAuthor;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return ValueListenableBuilder<_HistoryDialogModel>(
      valueListenable: model,
      builder: (context, m, _) {
        final confirmation = m.confirmation;
        if (confirmation == null) return const SizedBox.shrink();
        final row = rowFor(confirmation);
        final choose = confirmation.choose;
        final body = choose
            ? SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final author in row?.legacyAuthors ?? const <String>[])
                      Semantics(
                        identifier: 'reading-history-author-$author',
                        child: SizedBox(
                          width: double.infinity,
                          child: TextButton(
                            onPressed: () => onRemoveAuthor(author),
                            child: Text(author),
                          ),
                        ),
                      ),
                  ],
                ),
              )
            : Text(
                confirmation.name == null
                    ? l.readingHistoryClear
                    : confirmation.remove != null
                    ? l.readingHistoryRemoveAuthorConfirm(confirmation.remove!)
                    : l.readingHistoryDeleteConfirm(
                        '${confirmation.name}\n${row?.author ?? confirmation.author ?? ''}',
                      ),
              );
        return AlertDialog(
          title: Text(l.delete),
          content: body,
          actions: [
            if (!choose &&
                confirmation.remove == null &&
                (row?.combined ?? false) &&
                (row?.legacyAuthors.length ?? 0) > 1)
              Semantics(
                identifier: 'reading-history-author-choice',
                child: TextButton(
                  onPressed: m.busy ? null : onChooseAuthor,
                  child: Text(l.readingHistoryRemoveAuthor),
                ),
              ),
            Semantics(
              identifier: 'reading-history-confirm',
              child: TextButton(
                onPressed: choose || m.busy ? null : onConfirm,
                child: Text(l.confirm),
              ),
            ),
            Semantics(
              identifier: 'reading-history-cancel',
              child: TextButton(
                onPressed: m.busy ? null : onDismiss,
                child: Text(l.cancel),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ErrorDialog extends StatelessWidget {
  const _ErrorDialog({
    required this.model,
    required this.onRetry,
    required this.onDismiss,
  });

  final ValueListenable<_HistoryDialogModel> model;
  final VoidCallback onRetry, onDismiss;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return ValueListenableBuilder<_HistoryDialogModel>(
      valueListenable: model,
      builder: (context, m, _) {
        final error = m.error;
        if (error == null) return const SizedBox.shrink();
        return AlertDialog(
          content: Text(error),
          actions: [
            Semantics(
              identifier: 'reading-history-error-retry',
              child: TextButton(onPressed: onRetry, child: Text(l.retry)),
            ),
            Semantics(
              identifier: 'reading-history-error-cancel',
              child: TextButton(onPressed: onDismiss, child: Text(l.cancel)),
            ),
          ],
        );
      },
    );
  }
}

class _Cover extends StatefulWidget {
  const _Cover({
    required this.bridge,
    required this.coverKey,
    required this.cache,
    required this.tag,
    required this.width,
    required this.height,
  });

  final ReadingHistoryBridge bridge;
  final String coverKey;
  final Map<String, Future<Uint8List?>> cache;
  final String tag;
  final double width, height;

  @override
  State<_Cover> createState() => _CoverState();
}

class _CoverState extends State<_Cover> {
  Uint8List? bytes;
  bool requested = false;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      identifier: widget.tag,
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scale = View.of(context).devicePixelRatio;
            final width = (constraints.maxWidth * scale).round();
            final height = (constraints.maxHeight * scale).round();
            if (!requested && width > 0 && height > 0) {
              requested = true;
              _load(width, height);
            }
            final image = bytes;
            return Container(
              color: image == null ? Colors.white : null,
              child: image == null
                  ? null
                  : Image.memory(
                      image,
                      fit: BoxFit.cover,
                      gaplessPlayback: true,
                    ),
            );
          },
        ),
      ),
    );
  }

  void _load(int width, int height) {
    final cacheKey = '${widget.coverKey}@$width@$height';
    final existing = widget.cache[cacheKey];
    final Future<Uint8List?> future =
        existing ??
        widget.bridge
            .cover(widget.coverKey, width, height)
            .catchError((Object _) => null);
    if (existing == null) widget.cache[cacheKey] = future;
    unawaited(
      future.then((value) {
        if (mounted) setState(() => bytes = value);
      }),
    );
  }
}
