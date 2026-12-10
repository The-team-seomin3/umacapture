import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

final class KrPrepareGuardException implements Exception {
  const KrPrepareGuardException(this.message);

  final String message;

  @override
  String toString() => message;
}

// The runners in windows/runner/main.cpp use the same session-local name and
// refuse a second process while a handle to this object exists.
const _mutexName = 'umacapture_mutex';
const _killOnJobClose = 0x2000;
bool _readerJobInstalled = false;

/// Excludes both app variants and other preparation runs before opening the
/// package or data root. Apply also contains the Windows reader process tree.
Future<T> withKrPrepareGuard<T>(Future<T> Function() run, {required bool apply}) async {
  if (!Platform.isWindows) {
    throw const KrPrepareGuardException('Run the preparation executable from its Windows KR package.');
  }
  final mutex = _takeAppMutex();
  try {
    if (apply && !_readerJobInstalled) {
      _installReaderJob();
      _readerJobInstalled = true;
    }
    return await run();
  } finally {
    mutex.close();
  }
}

HANDLE _takeAppMutex() {
  // Keep creation and its thread-local error read together in leaf FFI calls.
  final kernel = DynamicLibrary.open('kernel32.dll');
  final createMutex = kernel
      .lookupFunction<Pointer Function(Pointer, Int32, Pointer<Utf16>), Pointer Function(Pointer, int, Pointer<Utf16>)>(
        'CreateMutexW',
        isLeaf: true,
      );
  final lastError = kernel.lookupFunction<Uint32 Function(), int Function()>('GetLastError', isLeaf: true);
  final clearError = kernel.lookupFunction<Void Function(Uint32), void Function(int)>('SetLastError', isLeaf: true);
  final name = _mutexName.toNativeUtf16();
  try {
    clearError(0);
    // Both callers arbitrate on object existence. Dart's isolate can move
    // between threads, so keep a handle without taking thread ownership.
    final handle = createMutex(nullptr, 0, name);
    final error = lastError();
    if (handle == nullptr) {
      throw KrPrepareGuardException('Cannot acquire the application startup lock (Windows error $error).');
    }
    if (error == ERROR_ALREADY_EXISTS) {
      HANDLE(handle).close();
      throw const KrPrepareGuardException('Close the other umacapture application or preparation run first.');
    }
    return HANDLE(handle);
  } finally {
    malloc.free(name);
  }
}

void _installReaderJob() {
  // An unnamed job with a non-inheritable handle. Children inherit membership
  // when created, without a gap between process launch and job assignment.
  final job = CreateJobObject(null, null);
  if (!job.value.isValid) {
    throw KrPrepareGuardException('Cannot create the reader job (Windows error ${job.error}).');
  }
  final limits = calloc<_ExtendedJobLimits>();
  var assigned = false;
  try {
    limits.ref.basic.limitFlags = _killOnJobClose;
    final configured = SetInformationJobObject(
      job.value,
      JobObjectExtendedLimitInformation,
      limits,
      sizeOf<_ExtendedJobLimits>(),
    );
    if (!configured.value) {
      throw KrPrepareGuardException('Cannot configure the reader job (Windows error ${configured.error}).');
    }
    final enrolled = AssignProcessToJobObject(job.value, GetCurrentProcess());
    if (!enrolled.value) {
      throw KrPrepareGuardException('Cannot place this process in the reader job (Windows error ${enrolled.error}).');
    }
    assigned = true;
  } finally {
    calloc.free(limits);
    if (!assigned) job.value.close();
    // After enrollment the handle belongs to the CLI's lifetime. Closing it
    // here would kill the CLI too. Windows closes it on any process exit.
  }
}

// winnt.h JOBOBJECT_BASIC_LIMIT_INFORMATION. The ExtendedLimitInformation
// layout also embeds six UInt64 IO_COUNTERS fields between the basic limits
// and the four pointer-sized memory fields.
final class _BasicJobLimits extends Struct {
  @Int64()
  external int perProcessUserTimeLimit;
  @Int64()
  external int perJobUserTimeLimit;
  @Uint32()
  external int limitFlags;
  @UintPtr()
  external int minimumWorkingSetSize;
  @UintPtr()
  external int maximumWorkingSetSize;
  @Uint32()
  external int activeProcessLimit;
  @UintPtr()
  external int affinity;
  @Uint32()
  external int priorityClass;
  @Uint32()
  external int schedulingClass;
}

final class _ExtendedJobLimits extends Struct {
  external _BasicJobLimits basic;
  @Array(6)
  external Array<Uint64> ioCounters;
  @UintPtr()
  external int processMemoryLimit;
  @UintPtr()
  external int jobMemoryLimit;
  @UintPtr()
  external int peakProcessMemoryUsed;
  @UintPtr()
  external int peakJobMemoryUsed;
}
