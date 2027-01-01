import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:legado_app/l10n/generated/app_localizations.dart';
import 'package:legado_app/embedded/reading_history/reading_history_bridge.dart';
import 'package:legado_app/embedded/reading_history/reading_history_page.dart';

Map<String, Object?> row(
  String key, {
  String name = 'Book',
  String author = 'Author',
  bool combined = false,
  List<String>? authors,
  String? chapter = 'Chapter',
}) => {
  'key': key,
  'name': name,
  'author': author,
  'combined': combined,
  'authors': authors ?? [author],
  'chapter': chapter,
  'readTime': '2 hours',
  'date': '2026-12-10',
};
Map<String, Object?> preferences({bool simple = false}) => {
  'enabled': true,
  'simple': simple,
  'days': false,
  'seconds': false,
  'fixed': false,
  'sort': 2,
  'fallback': null,
};
Map<String, Object?> fixture({int generation = 1, int revision = 1}) => {
  'generation': generation,
  'revision': revision,
  'ready': true,
  'loading': false,
  'busy': false,
  'preferencesDirty': false,
  'error': null,
  'query': '',
  'confirmation': null,
  'preferences': preferences(),
  'count': 2,
  'total': '3 hours',
  'top': [],
  'rows': [row('4:BookAuthor'), row('5:OtherBookAuthor')],
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('legado/reading_history');
  const events = MethodChannel('legado/reading_history/state');
  const embeddedUi = MethodChannel('legado/embedded_ui');
  late Map<String, Object?> native;
  late List<Map> calls;
  Completer<void>? gate;
  bool reject = false;
  bool failSnapshot = false;
  int snapshotRequests = 0;
  Completer<Object?>? snapshotGate;
  Map<String, Object?>? commandResponse;
  setUp(() {
    native = fixture();
    calls = [];
    gate = null;
    reject = false;
    failSnapshot = false;
    snapshotRequests = 0;
    snapshotGate = null;
    commandResponse = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      events,
      (_) async => null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      embeddedUi,
      (_) async => null,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      if (call.method == 'snapshot') {
        snapshotRequests++;
        if (snapshotGate != null) return await snapshotGate!.future;
        if (failSnapshot) {
          throw PlatformException(code: 'snapshot_unavailable');
        }
        return native;
      }
      if (call.method == 'cover') return null;
      final args = call.arguments as Map;
      calls.add(args);
      await gate?.future;
      if (reject) throw PlatformException(code: 'private_error');
      if (args['op'] == 'query') {
        // Native echoes the accepted query in the command reply.
        native = {...native, 'query': args['query']};
      }
      return commandResponse ??
          {...native, 'revision': (native['revision'] as int) + 1};
    });
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(events, null);
    binding.defaultBinaryMessenger.setMockMethodCallHandler(embeddedUi, null);
  });
  Future<void> app(
    WidgetTester tester,
    ReadingHistoryBridge bridge, {
    String locale = 'en',
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale(locale),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: ReadingHistoryPage(bridge: bridge),
      ),
    );
    if (settle) {
      await tester.pumpAndSettle();
    } else {
      await tester.pump();
      await tester.pump();
    }
  }

  test('snapshot parsing rejects duplicate row identities and bad shapes', () {
    expect(ReadingHistorySnapshot(fixture()).rows.length, 2);
    expect(
      () => ReadingHistorySnapshot({
        ...fixture(),
        'rows': [row('4:BookAuthor'), row('4:BookAuthor')],
      }),
      throwsFormatException,
    );
    expect(() => ReadingHistorySnapshot('malformed'), throwsFormatException);
  });
  test('retired native generation and old revisions cannot replace a current snapshot', () {
    final bridge = ReadingHistoryBridge();
    bridge.accept(fixture(revision: 5));
    bridge.accept(fixture(revision: 4));
    expect(bridge.latest!.revision, 5);
    bridge.accept(fixture(generation: 2));
    bridge.accept(fixture(revision: 100));
    expect(bridge.latest!.generation, 2);
    return bridge.close();
  });
  test('queued commands reject a retired reply without dispatching a second operation', () async {
    final bridge = ReadingHistoryBridge();
    await bridge.start();
    gate = Completer<void>();
    final first = bridge.command('open', {'key': '4:BookAuthor'});
    final firstFailure = expectLater(first, throwsStateError);
    final second = bridge.command('clear');
    final secondFailure = expectLater(second, throwsStateError);
    await Future<void>.delayed(Duration.zero);
    bridge.accept(fixture(generation: 2));
    gate!.complete();
    await firstFailure;
    await secondFailure;
    expect(calls.length, 1);
    await bridge.close();
  });
  testWidgets(
    'row tap opens the exact row key and the delete button dispatches delete',
    (tester) async {
      final bridge = ReadingHistoryBridge();
      await app(tester, bridge);
      expect(find.text('Book'), findsWidgets);
      await tester.tap(
        find.bySemanticsIdentifier('reading-history-row-4:BookAuthor'),
      );
      await tester.pumpAndSettle();
      expect(calls.single, {
        'op': 'open',
        'generation': 1,
        'key': '4:BookAuthor',
      });
      await tester.tap(
        find.bySemanticsIdentifier('reading-history-delete-5:OtherBookAuthor'),
      );
      await tester.pumpAndSettle();
      expect(calls.last, {
        'op': 'delete',
        'generation': 1,
        'key': '5:OtherBookAuthor',
      });
    },
  );
  testWidgets(
    'menu toggles and sort selection send exact preference commands',
    (tester) async {
      final bridge = ReadingHistoryBridge();
      await app(tester, bridge);
      await tester.tap(find.bySemanticsIdentifier('reading-history-menu'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.bySemanticsIdentifier('reading-history-pref-Simple'),
      );
      await tester.pumpAndSettle();
      expect(calls.single, {
        'op': 'preference',
        'generation': 1,
        'field': 'Simple',
        'value': true,
      });
      await tester.tap(find.bySemanticsIdentifier('reading-history-sort'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsIdentifier('reading-history-sort-1'));
      await tester.pumpAndSettle();
      expect(calls.last, {
        'op': 'preference',
        'generation': 1,
        'field': 'Sort',
        'value': 1,
      });
    },
  );
  testWidgets(
    'native confirmation drives the delete dialog and its confirm and dismiss commands',
    (tester) async {
      native = {
        ...fixture(),
        'confirmation': {
          'name': 'Book',
          'author': 'Author',
          'remove': null,
          'choose': false,
        },
      };
      final bridge = ReadingHistoryBridge();
      await app(tester, bridge);
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('Are you sure to delete Book\nAuthor?'), findsOneWidget);
      commandResponse = {...fixture(revision: 2)};
      await tester.tap(find.bySemanticsIdentifier('reading-history-confirm'));
      await tester.pumpAndSettle();
      expect(calls.single, {'op': 'confirm', 'generation': 1});
      expect(
        find.bySemanticsIdentifier('reading-history-confirm'),
        findsNothing,
      );
      // A later native confirmation reopens the dialog and dismiss closes it.
      bridge.accept({
        ...fixture(revision: 3),
        'confirmation': {
          'name': null,
          'author': null,
          'remove': null,
          'choose': false,
        },
      });
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('Clear records'), findsOneWidget);
      await tester.tap(find.bySemanticsIdentifier('reading-history-cancel'));
      await tester.pumpAndSettle();
      expect(calls.last, {'op': 'dismiss', 'generation': 1});
    },
  );
  testWidgets(
    'choose author confirmation lists legacy authors and removes one',
    (tester) async {
      native = {
        ...fixture(),
        'rows': [
          row('4:BookAuthor', combined: true, authors: ['Author', 'Other']),
        ],
        'confirmation': {
          'name': 'Book',
          'author': 'Author',
          'remove': null,
          'choose': true,
        },
      };
      final bridge = ReadingHistoryBridge();
      await app(tester, bridge);
      await tester.pump();
      await tester.pump();
      await tester.pumpAndSettle();
      expect(find.text('Remove author name'), findsNothing);
      await tester.tap(
        find.bySemanticsIdentifier('reading-history-author-Other'),
      );
      await tester.pumpAndSettle();
      expect(calls.single, {
        'op': 'removeAuthor',
        'generation': 1,
        'author': 'Other',
      });
    },
  );
  testWidgets('native error dialog retries through dismissError plus retry', (
    tester,
  ) async {
    native = {...fixture(), 'error': 'native failure'};
    commandResponse = {...fixture(revision: 5), 'error': null};
    final bridge = ReadingHistoryBridge();
    await app(tester, bridge);
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('native failure'), findsOneWidget);
    await tester.tap(find.bySemanticsIdentifier('reading-history-error-retry'));
    await tester.pumpAndSettle();
    expect(calls.map((c) => c['op']), ['dismissError', 'retry']);
    expect(find.text('native failure'), findsNothing);
  });
  testWidgets('simple layout prefixes authors and hides covers and chapters', (
    tester,
  ) async {
    native = {
      ...fixture(),
      'preferences': preferences(simple: true),
      'rows': [row('4:BookJane', name: 'Book', author: 'Jane')],
    };
    final bridge = ReadingHistoryBridge();
    await app(tester, bridge, locale: 'zh');
    expect(find.text('作者：Jane'), findsOneWidget);
    expect(find.text('暂无章节数据'), findsNothing);
    expect(
      find.bySemanticsIdentifier('reading-history-cover-4:BookJane'),
      findsNothing,
    );
    expect(
      find.bySemanticsIdentifier('reading-history-compact-summary'),
      findsOneWidget,
    );
  });
  testWidgets(
    'busy snapshots disable row actions while progress stays visible',
    (tester) async {
      final bridge = ReadingHistoryBridge();
      await app(tester, bridge);
      bridge.accept({...fixture(revision: 2), 'busy': true});
      await tester.pump(); // Deliver the async broadcast snapshot.
      await tester.pump(); // Render busy controls without settling an indeterminate bar.
      expect(find.byType(LinearProgressIndicator), findsOneWidget);
      await tester.tap(
        find.bySemanticsIdentifier('reading-history-row-4:BookAuthor'),
      );
      expect(calls, isEmpty);
    },
  );
  testWidgets(
    'restored draft query populates the search field without echo overwrites',
    (tester) async {
      native = {...fixture(), 'query': 'saved'};
      final bridge = ReadingHistoryBridge();
      await app(tester, bridge);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'saved',
      );
      await tester.enterText(find.byType(TextField), 'typed');
      await tester.pumpAndSettle();
      expect(calls.single, {'op': 'query', 'generation': 1, 'query': 'typed'});
      bridge.accept({...fixture(revision: 3), 'query': 'typed'});
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'typed',
      );
    },
  );
  testWidgets(
    'failed first snapshot reconnects via bridge retry without a null-generation command',
    (tester) async {
      failSnapshot = true;
      await app(tester, ReadingHistoryBridge(), settle: false);
      expect(snapshotRequests, 1);
      expect(tester.takeException(), isNull);
      expect(
        find.bySemanticsIdentifier('reading-history-bridge-retry'),
        findsOneWidget,
      );
      failSnapshot = false;
      await tester.tap(
        find.bySemanticsIdentifier('reading-history-bridge-retry'),
      );
      await tester.pumpAndSettle();
      expect(snapshotRequests, 2);
      expect(calls, isEmpty);
      expect(
        find.bySemanticsIdentifier('reading-history-row-4:BookAuthor'),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'pending first snapshot is loading only with no premature retry commands',
    (tester) async {
      snapshotGate = Completer<Object?>();
      try {
        await app(tester, ReadingHistoryBridge(), settle: false);
        expect(snapshotRequests, 1);
        expect(tester.takeException(), isNull);
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(
          find.bySemanticsIdentifier('reading-history-bridge-retry'),
          findsNothing,
        );
        expect(calls, isEmpty);
      } finally {
        snapshotGate!.complete(native);
        await tester.pumpAndSettle();
      }
    },
  );
}
