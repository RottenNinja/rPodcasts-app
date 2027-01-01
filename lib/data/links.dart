import 'dart:io';

import 'package:flutter/services.dart';

/// Opens a web or mail address in whatever the system has for it; false when nothing could.
Future<bool> openLink(String url) async {
  try {
    if (Platform.isLinux) return await _run('xdg-open', [url]);
    if (Platform.isWindows) return await _run('rundll32', ['url.dll,FileProtocolHandler', url]);
    return await const MethodChannel('rpodcasts/links').invokeMethod<bool>('open', url) ?? false;
  } catch (_) {
    return false;
  }
}

Future<bool> _run(String command, List<String> args) async {
  final process = await Process.start(command, args);
  process.stdout.drain<void>();
  process.stderr.drain<void>();
  // xdg-open can stay up as long as the browser it started, which counts as opened.
  return await process.exitCode.timeout(const Duration(seconds: 5), onTimeout: () => 0) == 0;
}
