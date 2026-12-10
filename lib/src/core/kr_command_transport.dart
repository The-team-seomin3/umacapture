import 'dart:convert';
import 'dart:io';

typedef KrProcessOutput = ({int exitCode, String stdout, String stderr});

abstract interface class KrCommandTransport {
  Future<KrProcessOutput> execute(String executable, List<String> arguments);
  Future<void> cancel();
}

extension KrReaderExecution on KrCommandTransport {
  /// Notify the correction queue only while it is invoking a reader. Receipt
  /// lookup and validation on either side of this call can also take time.
  Future<KrProcessOutput> executeReader(
    String executable,
    List<String> arguments, {
    void Function(bool running)? onReaderExecution,
  }) async {
    onReaderExecution?.call(true);
    try {
      return await execute(executable, arguments);
    } finally {
      onReaderExecution?.call(false);
    }
  }
}

class LocalKrCommandTransport implements KrCommandTransport {
  Process? _process;
  bool _cancelled = false;

  @override
  Future<KrProcessOutput> execute(String executable, List<String> arguments) async {
    if (_process != null) throw StateError('이미 실행 중입니다.');
    _cancelled = false;
    final process = await Process.start(executable, arguments, runInShell: false);
    _process = process;
    if (_cancelled) process.kill();
    try {
      final stdout = utf8.decoder.bind(process.stdout).join();
      final stderr = utf8.decoder.bind(process.stderr).join();
      final code = await process.exitCode;
      final result = (exitCode: code, stdout: await stdout, stderr: await stderr);
      if (_cancelled) throw StateError('작업을 취소했습니다. 저장된 산출물은 보존됩니다. 새 작업 폴더로 재시도하세요.');
      return result;
    } finally {
      _process = null;
    }
  }

  @override
  Future<void> cancel() async {
    _cancelled = true;
    _process?.kill();
    await _process?.exitCode;
  }
}
