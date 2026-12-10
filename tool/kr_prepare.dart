import 'dart:async';
import 'dart:io';

import 'package:umacapture/src/core/kr_prepare_io.dart';

Future<void> main(List<String> args) async {
  final cancellation = KrPrepareCancellation();
  final interrupts = <StreamSubscription<ProcessSignal>>[];
  for (final signal in [ProcessSignal.sigint, ProcessSignal.sigterm]) {
    try {
      interrupts.add(
        signal.watch().listen((_) {
          unawaited(cancellation.cancel().catchError((Object error) => stderr.writeln(error)));
        }),
      );
    } on UnsupportedError {
      // Windows only supports watching Ctrl+C here. The Job Object also covers forced exit.
    } on SignalException {
      // Some runtime hosts do not support installing a watcher for this signal.
    }
  }
  try {
    exitCode = await runKrPrepare(args, output: stdout, errors: stderr, cancellation: cancellation);
  } finally {
    for (final subscription in interrupts) {
      await subscription.cancel();
    }
  }
}
