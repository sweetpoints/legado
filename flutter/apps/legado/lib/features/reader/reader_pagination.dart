import 'package:flutter/painting.dart';

/// A visible range in a chapter. Both values are UTF-16 offsets into the
/// original chapter text.
class ReaderPageRange {
  const ReaderPageRange(this.start, this.end);

  final int start;
  final int end;
}

/// Builds deterministic page ranges from the same text metrics used by the
/// reader. Page numbers are presentation state and never replace the stored
/// UTF-16 reading position.
class ReaderPaginator {
  const ReaderPaginator._();

  static List<ReaderPageRange> layout({
    required String text,
    required TextStyle style,
    required TextDirection textDirection,
    required TextScaler textScaler,
    required double width,
    required double height,
  }) {
    if (text.isEmpty) return const [ReaderPageRange(0, 0)];
    if (!width.isFinite || !height.isFinite || width <= 0 || height <= 0) {
      return [ReaderPageRange(0, text.length)];
    }

    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: textDirection,
      textScaler: textScaler,
    )..layout(maxWidth: width);
    final metrics = painter.computeLineMetrics();
    if (metrics.isEmpty) {
      painter.dispose();
      return [ReaderPageRange(0, text.length)];
    }

    final pages = <ReaderPageRange>[];
    var cursor = 0;
    var lineIndex = 0;
    var pageStart = 0;
    var pageEnd = 0;
    var usedHeight = 0.0;
    while (cursor < text.length && lineIndex < metrics.length) {
      final range = painter.getLineBoundary(TextPosition(offset: cursor));
      var lineStart = range.start.clamp(0, text.length).toInt();
      var lineEnd = range.end.clamp(0, text.length).toInt();
      if (lineStart > cursor) lineStart = cursor;
      if (lineEnd < text.length && text.codeUnitAt(lineEnd) == 13) {
        lineEnd++;
        if (lineEnd < text.length && text.codeUnitAt(lineEnd) == 10) {
          lineEnd++;
        }
      } else if (lineEnd < text.length && text.codeUnitAt(lineEnd) == 10) {
        lineEnd++;
      }
      if (lineEnd <= cursor) {
        lineEnd = (cursor + 1).clamp(0, text.length).toInt();
      }
      final lineHeight = metrics[lineIndex].height;
      if (pageEnd > pageStart && usedHeight + lineHeight > height) {
        pages.add(ReaderPageRange(pageStart, pageEnd));
        pageStart = lineStart;
        usedHeight = 0;
      }
      usedHeight += lineHeight;
      pageEnd = lineEnd;
      cursor = lineEnd;
      lineIndex++;
    }
    painter.dispose();
    pageEnd = text.length;
    if (pageEnd > pageStart || pages.isEmpty) {
      pages.add(ReaderPageRange(pageStart, pageEnd));
    }
    return List.unmodifiable(pages);
  }

  static int pageForOffset(List<ReaderPageRange> pages, int offset) {
    if (pages.isEmpty) return 0;
    for (var index = 0; index < pages.length; index++) {
      final page = pages[index];
      if (offset < page.end || index == pages.length - 1) return index;
    }
    return pages.length - 1;
  }
}
