import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/links.dart';

/// A run of a feed's text: plain, a link to [href], or a timestamp at [seek] seconds.
typedef TextPart = ({String text, String? href, int? seek});

final _scripts = RegExp(r'<(script|style)[\s\S]*?</\1>|<!--[\s\S]*?-->', caseSensitive: false);
final _breaks = RegExp(r'<(br|/p|/li|/h\d)\b[^>]*>', caseSensitive: false);
final _otherTags = RegExp(r'<(?!/?a[\s/>])[^>]+>', caseSensitive: false);
final _blankLines = RegExp(r'\n{3,}');
final _anchor = RegExp(r'<a\b([^>]*)>([\s\S]*?)(?:</a\s*>|(?=<a\b)|$)', caseSensitive: false);
final _strayTags = RegExp(r'</a\s*>', caseSensitive: false);
final _href = RegExp(r'''\bhref\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))''', caseSensitive: false);
final _scheme = RegExp(r'^(https?://|mailto:)', caseSensitive: false);
final _entity = RegExp(r'&(#\d+|#[xX][0-9a-fA-F]+|amp|lt|gt|quot|apos|nbsp);');
final _bare = RegExp(r'''((?:https?://|mailto:)[^\s<>"']+[^\s<>"'.,;:!?)\]])|\b(?:(\d{1,2}):)?([0-5]?\d):([0-5]\d)\b''');

String _decode(String s) => s.replaceAllMapped(_entity, (m) {
  final name = m[1]!;
  if (!name.startsWith('#')) return const {'amp': '&', 'lt': '<', 'gt': '>', 'quot': '"', 'apos': "'", 'nbsp': ' '}[name]!;
  final code = name[1] == 'x' || name[1] == 'X' ? int.tryParse(name.substring(2), radix: 16) : int.tryParse(name.substring(1));
  return code == null || code > 0x10FFFF ? m[0]! : String.fromCharCode(code);
});

/// What a feed's HTML says, without the markup, split where its links and timestamps are.
List<TextPart> textParts(String html, {required bool timestamps}) {
  final source = html.replaceAll(_scripts, '').replaceAll(_breaks, '\n').replaceAll(_otherTags, '').replaceAll(_blankLines, '\n\n').trim();
  final parts = <TextPart>[];

  void plain(String chunk) {
    final text = _decode(chunk.replaceAll(_strayTags, ''));
    var last = 0;
    for (final m in _bare.allMatches(text)) {
      final url = m[1];
      if (url == null && !timestamps) continue;
      parts.add((text: text.substring(last, m.start), href: null, seek: null));
      final secs = url != null ? null : (int.tryParse(m[2] ?? '0') ?? 0) * 3600 + int.parse(m[3]!) * 60 + int.parse(m[4]!);
      parts.add((text: m[0]!, href: url, seek: secs));
      last = m.end;
    }
    parts.add((text: text.substring(last), href: null, seek: null));
  }

  var last = 0;
  for (final m in _anchor.allMatches(source)) {
    plain(source.substring(last, m.start));
    final h = _href.firstMatch(m[1]!);
    final href = _decode(h?[1] ?? h?[2] ?? h?[3] ?? '').trim();
    if (_scheme.hasMatch(href)) {
      parts.add((text: _decode(m[2]!), href: href, seek: null));
    } else {
      plain(m[2]!);
    }
    last = m.end;
  }
  plain(source.substring(last));
  return parts;
}

/// A feed's HTML as selectable text, with links that open and, given [onSeek], timestamps that seek.
class LinkedText extends StatefulWidget {
  const LinkedText(this.html, {super.key, required this.onSeek, required this.style, this.maxLines});
  final String html;
  final void Function(int secs)? onSeek;
  final TextStyle? style;
  final int? maxLines;

  @override
  State<LinkedText> createState() => _LinkedTextState();
}

class _LinkedTextState extends State<LinkedText> {
  final _taps = <TapGestureRecognizer>[];
  late List<TextPart> _parts;

  @override
  void initState() {
    super.initState();
    _parse();
  }

  @override
  void didUpdateWidget(LinkedText old) {
    super.didUpdateWidget(old);
    if (old.html != widget.html || (old.onSeek == null) != (widget.onSeek == null)) _parse();
  }

  void _parse() => _parts = textParts(widget.html, timestamps: widget.onSeek != null);

  void _disposeTaps() {
    for (final t in _taps) {
      t.dispose();
    }
    _taps.clear();
  }

  @override
  void dispose() {
    _disposeTaps();
    super.dispose();
  }

  TextSpan _span(TextPart p, Color color) {
    final TextStyle style;
    final VoidCallback onTap;
    if (p.href case final href?) {
      style = TextStyle(color: color, decoration: TextDecoration.underline, decorationColor: color);
      onTap = () => openOrCopyLink(context, href);
    } else if (p.seek case final secs?) {
      style = TextStyle(color: color, fontFamily: 'monospace');
      onTap = () => widget.onSeek!(secs);
    } else {
      return TextSpan(text: p.text);
    }
    final tap = TapGestureRecognizer()..onTap = onTap;
    _taps.add(tap);
    return TextSpan(text: p.text, style: style, recognizer: tap, mouseCursor: SystemMouseCursors.click);
  }

  @override
  Widget build(BuildContext context) {
    _disposeTaps();
    final color = Theme.of(context).colorScheme.primary;
    return SelectionArea(
      child: Text.rich(
        TextSpan(children: [for (final p in _parts) _span(p, color)]),
        style: widget.style,
        maxLines: widget.maxLines,
        overflow: widget.maxLines == null ? null : TextOverflow.ellipsis,
      ),
    );
  }
}

/// Opens a link, or copies it and says so when nothing could open it.
Future<void> openOrCopyLink(BuildContext context, String url) async {
  final messenger = ScaffoldMessenger.of(context);
  if (await openLink(url)) return;
  await Clipboard.setData(ClipboardData(text: url));
  messenger.showSnackBar(const SnackBar(content: Text("Couldn't open the link, so it was copied")));
}
