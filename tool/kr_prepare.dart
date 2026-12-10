import 'dart:async';
import 'dart:io';

import 'package:umacapture/src/core/kr_prepare_io.dart';

Future<void> main(List<String> args) async {
  final cancellation = KrPrepareCancellation();
  final interrupts = <StreamSubscription<ProcessSignal>>[];
  // Dart supports watching Ctrl+C on Windows. The Job Object covers forced exit.
  for (final signal in [ProcessSignal.sigint, if (!Platform.isWindows) ProcessSignal.sigterm]) {
    try {
      interrupts.add(
        signal.watch().listen(
          (_) => unawaited(cancellation.cancel().catchError((Object error) => stderr.writeln(error))),
          onError: (Object error) => stderr.writeln(error),
        ),
      );
    } on UnsupportedError catch (error) {
      stderr.writeln(error);
    } on SignalException catch (error) {
      stderr.writeln(error);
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
