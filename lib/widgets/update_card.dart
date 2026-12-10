import 'dart:io';

import 'package:flutter/material.dart';

import '../update.dart';

/// 设置页「应用更新」卡 + 启动自动检查弹框（M21）。
///
/// 流程：检查更新（拉 daily-data 分支上的 version.json，与本机 build
/// 号比）→ 有新版就展示版本号与更新说明 → 下载 APK（带进度）→ 调起
/// 系统安装器覆盖安装。下载与安装的实际动作共用 [_UpdateFlow]，
/// 卡片内嵌与弹框两种呈现走同一套逻辑。

/// 启动自动检查：一天最多一次，忽略过的版本不再弹。拉不到清单、
/// 没有新版、通道异常都静默——自动检查永远不许打扰到阅读。
Future<void> maybeAutoCheckForUpdate(BuildContext context) async {
  try {
    if (!await shouldAutoCheck(null)) return;
    final result = await UpdateService().check();
    if (!result.hasUpdate) {
      await markAutoChecked();
      return;
    }
    final remote = result.remote!;
    if (!await shouldAutoCheck(remote.build)) return;
    await markAutoChecked();
    if (!context.mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('发现新版本 v${remote.version}'),
        content: Text(
          remote.notes.isEmpty ? '有新版本可用，建议现在更新。' : remote.notes,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('以后再说'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('立即更新'),
          ),
        ],
      ),
    );
    if (go == false) {
      await markAutoChecked(dismissedBuild: remote.build);
      return;
    }
    if (go == true && context.mounted) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: Text('更新到 v${remote.version}'),
          content: _UpdateFlow(remote: remote),
        ),
      );
    }
  } catch (_) {
    // 自动检查全程静默：任何异常都当无事发生。
  }
}

class UpdateCard extends StatefulWidget {
  const UpdateCard({super.key});

  @override
  State<UpdateCard> createState() => _UpdateCardState();
}

class _UpdateCardState extends State<UpdateCard> {
  final _service = UpdateService();
  InstalledVersion? _installed;
  RemoteVersion? _available;
  bool _checking = false;
  String? _statusText;

  @override
  void initState() {
    super.initState();
    _service.installedVersion().then((v) {
      if (mounted) setState(() => _installed = v);
    });
  }

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _statusText = null;
    });
    final result = await _service.check();
    if (!mounted) return;
    setState(() {
      _checking = false;
      _installed = result.installed ?? _installed;
      if (result.remote == null || result.installed == null) {
        _available = null;
        _statusText = '检查失败，稍后再试（需要联网）。';
      } else if (result.hasUpdate) {
        _available = result.remote;
        _statusText = null;
      } else {
        _available = null;
        _statusText = '已是最新版本。';
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final installed = _installed;
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.system_update_outlined),
                const SizedBox(width: 8),
                Text('应用更新',
                    style: theme.textTheme.titleMedium
                        ?.copyWith(fontWeight: FontWeight.w700)),
                const Spacer(),
                Text(
                  installed == null
                      ? '当前版本 …'
                      : '当前版本 v${installed.name}（${installed.code}）',
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (_available == null) ...[
              Row(
                children: [
                  FilledButton.tonal(
                    onPressed: _checking ? null : _check,
                    child: _checking
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('检查更新'),
                  ),
                  if (_statusText != null) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        _statusText!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                          height: 1.5,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ] else ...[
              Text(
                '发现新版本 v${_available!.version}',
                style: theme.textTheme.bodyMedium
                    ?.copyWith(fontWeight: FontWeight.w600),
              ),
              if (_available!.notes.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  _available!.notes,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
                ),
              ],
              const SizedBox(height: 8),
              _UpdateFlow(remote: _available!),
            ],
            const SizedBox(height: 6),
            Text(
              '更新包从自家服务器下载（服务器不可达时自动走 GitHub 兜底），签名与当前版本一致，覆盖安装不会丢数据（收藏、设置、API Key 都在）。',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: theme.colorScheme.outline, height: 1.5),
            ),
          ],
        ),
      ),
    );
  }
}

/// 下载 + 安装的实际流程（卡片与弹框共用）。
/// 状态机：待下载 → 下载中（进度）→ 已下好（可安装）→ 拉起安装器。
/// 权限没开时先跳系统设置页，回来点「安装」即可（包已下好，不重下）。
class _UpdateFlow extends StatefulWidget {
  final RemoteVersion remote;
  const _UpdateFlow({required this.remote});

  @override
  State<_UpdateFlow> createState() => _UpdateFlowState();
}

class _UpdateFlowState extends State<_UpdateFlow> {
  final _service = UpdateService();
  bool _downloading = false;
  double? _progress;
  File? _apk;
  String? _error;

  @override
  void initState() {
    super.initState();
    _service.existingDownload(widget.remote.build).then((f) {
      if (mounted && f != null) setState(() => _apk = f);
    });
  }

  Future<void> _download() async {
    setState(() {
      _downloading = true;
      _progress = null;
      _error = null;
    });
    try {
      final f = await _service.download(widget.remote, (p) {
        if (mounted) setState(() => _progress = p);
      });
      if (mounted) {
        setState(() {
          _downloading = false;
          _apk = f;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _downloading = false;
          _error = '下载失败，检查网络后再试。';
        });
      }
    }
  }

  Future<void> _install() async {
    final apk = _apk;
    if (apk == null) return;
    if (!await _service.canInstall()) {
      await _service.openInstallSettings();
      if (mounted) {
        setState(() => _error = '先在系统设置里允许本 App 安装未知应用，回来再点「安装」。');
      }
      return;
    }
    final ok = await _service.install(apk);
    if (mounted && !ok) {
      setState(() => _error = '安装器没拉起来，再点一次试试。');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_downloading) {
      return Row(
        children: [
          Expanded(
            child: LinearProgressIndicator(value: _progress),
          ),
          const SizedBox(width: 12),
          Text(
            _progress == null
                ? '下载中…'
                : '下载中 ${(_progress! * 100).toStringAsFixed(0)}%',
            style: theme.textTheme.bodySmall,
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            if (_apk == null)
              FilledButton(
                onPressed: _download,
                child: const Text('下载更新'),
              )
            else
              FilledButton(
                onPressed: _install,
                child: const Text('安装'),
              ),
            if (_error != null) ...[
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  _error!,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: theme.colorScheme.error, height: 1.5),
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}
