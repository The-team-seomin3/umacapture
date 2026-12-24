import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '/src/core/campaign_queue.dart';

const _fieldLabels = {
  'python': '로컬 Python 실행 파일',
  'model': '한국어 PP-OCRv5 ONNX 모델',
  'master': '한국 게임 원본 master.mdb',
  'master_sha256': '한국 게임 원본 master SHA-256',
  'module': '캡처와 일치하는 모듈 폴더',
  'config': '캡처와 일치하는 recognizer.json',
};

const _statusLabels = {
  'attention': '확인 필요',
  'eligible': '처리 가능',
  'current': '최신',
  'partial': '부분 확인',
  'queued': '대기 중',
  'preparing': '재시도 준비 중',
  'checking': '저장 결과 확인 중',
  'running': '보정 중',
  'validating': '판독 결과 확인 중',
  'missing': '입력 누락',
  'notApplicable': '해당 없음',
  'incompatible': '호환되지 않음',
  'error': '처리 실패',
  'cancelled': '취소됨',
};

String _inspectionProgress(CampaignQueueState state) {
  final completed = state.inspectionTotal - state.remaining;
  return '${state.inspectionPaused ? '검사 일시 중지' : '검사 중'} · $completed/${state.inspectionTotal}건';
}

/// App-wide status remains visible while the dialog is closed.
class KrInspectionStatus extends ConsumerWidget {
  const KrInspectionStatus({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(campaignQueueProvider);
    if (!state.inspecting && state.summary == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(state.inspecting ? _inspectionProgress(state) : state.summary!)),
          if (state.inspecting)
            TextButton(
              onPressed: ref.read(campaignQueueProvider.notifier).cancelInspection,
              child: const Text('검사 취소'),
            ),
        ],
      ),
    );
  }
}

class KrCampaignDialog extends ConsumerStatefulWidget {
  const KrCampaignDialog({super.key, required this.defaults});
  final Map<String, String> defaults;

  @override
  ConsumerState<KrCampaignDialog> createState() => _KrCampaignDialogState();
}

class _KrCampaignDialogState extends ConsumerState<KrCampaignDialog> {
  final _selected = <String>{};
  final _edited = <String>{};
  final _fields = <String, TextEditingController>{};
  String? _message;
  bool _refreshing = false;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    final saved = ref.read(campaignQueueProvider).config;
    for (final key in _fieldLabels.keys) {
      _fields[key] = TextEditingController(text: saved[key] ?? widget.defaults[key] ?? '');
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _refresh();
    });
  }

  @override
  void dispose() {
    for (final field in _fields.values) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _refresh() async {
    if (_refreshing) return;
    setState(() {
      _refreshing = true;
      _message = null;
    });
    try {
      await ref.read(campaignQueueProvider.notifier).inventory();
    } catch (error) {
      if (mounted) setState(() => _message = '목록을 읽지 못했습니다. $error');
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _message = null;
    });
    try {
      final queue = ref.read(campaignQueueProvider.notifier);
      await queue.configure({for (final entry in _fields.entries) entry.key: entry.value.text.trim()});
      if (!mounted) return;
      await _refresh();
      if (mounted && _message == null && ref.read(campaignQueueProvider).error == null) {
        setState(() => _message = '보정 설정을 저장했습니다.');
      }
    } catch (error) {
      if (mounted) setState(() => _message = '설정을 저장하지 못했습니다. $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pick(String key) async {
    try {
      final value = key == 'module' ? await FilePicker.getDirectoryPath() : (await FilePicker.pickFile())?.path;
      if (mounted && value != null) {
        _edited.add(key);
        _fields[key]!.text = value;
      }
    } catch (error) {
      if (mounted) setState(() => _message = '경로를 선택하지 못했습니다. $error');
    }
  }

  Future<void> _enqueue(List<String> keys) async {
    final entries = ref.read(campaignQueueProvider).entries;
    final unknown = keys.where((key) => entries[key]?.knownKr == false).toList();
    if (unknown.isNotEmpty) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('한국어 캡처 확인'),
          content: Text('선택한 기록 중 ${unknown.length}건은 캡처 언어가 확인되지 않았습니다. 한국어 게임에서 캡처한 기록인가요?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('돌아가기')),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('한국어 캡처로 확인')),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    try {
      await ref.read(campaignQueueProvider.notifier).enqueue(keys, confirmKorean: unknown.isNotEmpty);
      if (mounted) {
        setState(() {
          _selected.removeAll(keys);
          _message = null;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _message = '보정을 시작하지 못했습니다. $error');
    }
  }

  Future<void> _cancel() async {
    try {
      await ref.read(campaignQueueProvider.notifier).cancelPending();
    } catch (error) {
      if (mounted) setState(() => _message = '대기 작업을 취소하지 못했습니다. $error');
    }
  }

  Widget _settings() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      for (final entry in _fieldLabels.entries)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: TextField(
            key: ValueKey('campaign-${entry.key}'),
            controller: _fields[entry.key],
            enabled: !_saving,
            onChanged: (_) => _edited.add(entry.key),
            decoration: InputDecoration(
              labelText: entry.value,
              border: const OutlineInputBorder(),
              suffixIcon: entry.key == 'master_sha256'
                  ? null
                  : IconButton(
                      onPressed: _saving ? null : () => _pick(entry.key),
                      icon: const Icon(Icons.folder_open),
                      tooltip: '로컬 경로 선택',
                    ),
            ),
          ),
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: FilledButton(onPressed: _saving ? null : _save, child: const Text('보정 설정 저장')),
      ),
    ],
  );

  Future<void> _copy(String id) async {
    try {
      await Clipboard.setData(ClipboardData(text: id));
      if (mounted) setState(() => _message = '캡처 UUID를 복사했습니다.');
    } catch (_) {
      if (mounted) setState(() => _message = '캡처 UUID를 복사하지 못했습니다.');
    }
  }

  Widget _records(CampaignQueueState state) {
    final entries = state.entries;
    final eligible = entries.keys.where((key) => entries[key]!.canProcess).toList();
    final selected = eligible.where(_selected.contains).toList();
    final known = eligible.where((key) => entries[key]!.knownKr).toList();
    final rows = entries.entries.toList();
    final queue = ref.read(campaignQueueProvider.notifier);
    final selectable = entries.keys
        .where((k) => entries[k]!.knownKr && (entries[k]!.canProcess || entries[k]!.status == 'current'))
        .toSet();
    final checking = _selected.intersection(selectable);
    final disabled = state.busy || _refreshing || _saving || state.inspecting;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              TextButton.icon(
                onPressed: _refreshing || state.inspecting ? null : _refresh,
                icon: const Icon(Icons.refresh),
                label: const Text('새로고침'),
              ),
              OutlinedButton(
                onPressed: disabled || checking.isEmpty ? null : () => queue.inspect(checking),
                child: Text('선택 검사 (${checking.length})'),
              ),
              OutlinedButton(
                onPressed: disabled || !entries.values.any((row) => row.knownKr) ? null : () => queue.inspect(),
                child: const Text('전체 검사'),
              ),
              if (state.inspecting)
                TextButton(onPressed: queue.cancelInspection, child: Text('검사 취소 (남은 ${state.remaining}건)')),
              FilledButton(
                onPressed: selected.isEmpty || _refreshing || state.inspecting ? null : () => _enqueue(selected),
                child: Text('선택한 기록 처리 (${selected.length})'),
              ),
              OutlinedButton(
                onPressed: known.isEmpty || _refreshing || state.inspecting ? null : () => _enqueue(known),
                child: Text('확인된 KR 기록 모두 처리 (${known.length})'),
              ),
              if (state.busy || entries.values.any((entry) => entry.status == 'queued'))
                TextButton(onPressed: _cancel, child: const Text('대기 작업 취소')),
            ],
          ),
        ),
        Text('마지막 전체 검사 성공 · ${state.lastFullCheck?.toLocal().toString().split('.').first ?? '없음'}'),
        if (state.inspecting) Text(_inspectionProgress(state)),
        if (state.summary != null) Text(state.summary!),
        if (state.restorePaused) const Text('캡처가 끝나면 기존 기록 확인을 계속합니다.'),
        if (state.busy) Text('확인된 결과 ${state.verifiedResultCount}개'),
        if (_refreshing) const LinearProgressIndicator(),
        Expanded(
          child: rows.isEmpty
              ? Center(child: Text(_refreshing ? '기록 확인 중' : '보정할 기존 기록이 없습니다.'))
              : ListView.builder(
                  itemCount: rows.length,
                  itemBuilder: (context, index) {
                    final row = rows[index];
                    final entry = row.value;
                    final canSelect = entry.canProcess || selectable.contains(row.key);
                    String label(String stage, String status) {
                      final saved = state.saved.contains('${row.key}/$stage');
                      if (saved) return status == 'partial' ? '저장됨 (부분)' : '저장됨 (완료)';
                      return _statusLabels[status] ?? status;
                    }

                    final details = [
                      '캠페인 ${label('campaign', entry.status)}',
                      '평가점·스탯 ${label('numeric', entry.numeric.status)}',
                      if (entry.numeric.detail.isNotEmpty) entry.numeric.detail,
                      '녹색 스킬 ${label('greenSkill', entry.greenSkill.status)}',
                      if (entry.greenSkill.detail.isNotEmpty) entry.greenSkill.detail,
                      if (!entry.knownKr) '캡처 언어 미확인',
                      if (entry.detail.isNotEmpty) entry.detail,
                    ].join(' · ');
                    return Row(
                      children: [
                        Expanded(
                          child: CheckboxListTile(
                            key: ValueKey(row.key),
                            title: Text('${entry.shelf == 'archive' ? '보관' : '활성'} · ${entry.id}'),
                            subtitle: Text(details),
                            value: canSelect && _selected.contains(row.key),
                            onChanged: canSelect && !state.inspecting
                                ? (value) => setState(() {
                                    if (value == true) {
                                      _selected.add(row.key);
                                    } else {
                                      _selected.remove(row.key);
                                    }
                                  })
                                : null,
                          ),
                        ),
                        IconButton(
                          tooltip: '캡처 UUID 복사',
                          icon: const Icon(Icons.copy),
                          onPressed: () => _copy(entry.id),
                        ),
                      ],
                    );
                  },
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(campaignQueueProvider);
    ref.listen(campaignQueueProvider.select((state) => state.config), (_, config) {
      for (final entry in config.entries) {
        if (!_edited.contains(entry.key)) _fields[entry.key]?.text = entry.value;
      }
    });
    return Dialog(
      child: SizedBox(
        width: 760,
        height: 600,
        child: DefaultTabController(
          length: 2,
          child: Column(
            children: [
              ListTile(
                title: const Text('전당 기록 보정'),
                trailing: IconButton(
                  onPressed: () => Navigator.pop(context),
                  tooltip: '닫기',
                  icon: const Icon(Icons.close),
                ),
              ),
              const TabBar(
                tabs: [
                  Tab(text: '기존 기록'),
                  Tab(text: '보정 설정'),
                ],
              ),
              if (state.error != null) Text(state.error!, maxLines: 2, overflow: TextOverflow.ellipsis),
              if (_message != null) Padding(padding: const EdgeInsets.all(8), child: SelectableText(_message!)),
              Expanded(child: TabBarView(children: [_records(state), _settings()])),
            ],
          ),
        ),
      ),
    );
  }
}
