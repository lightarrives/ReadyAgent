import 'dart:async';

import 'package:flutter/material.dart';

import '../model_service/services/model_service_usage.dart';
import 'services/employee_model_catalog.dart';
import 'services/local_model_client.dart';

/// Workspace-scoped menu data only. Sending still verifies the active service
/// and the selected model independently of this cache.
class EmployeeModelMenuCache {
  EmployeeModelMenuCache({this.maxAge = const Duration(minutes: 5)});

  final Duration maxAge;
  final _entries = <String, ({EmployeeModelCatalog catalog, Stopwatch age})>{};
  final _pending = <String, Future<EmployeeModelCatalog>>{};

  EmployeeModelCatalog? peek(String engine) => _entries[engine]?.catalog;

  Future<EmployeeModelCatalog> read(
    String engine,
    Future<EmployeeModelCatalog> Function(String) load, {
    bool refresh = false,
  }) {
    if (!refresh) {
      final pending = _pending[engine];
      if (pending != null) return pending;
      final entry = _entries[engine];
      if (entry != null && entry.age.elapsed < maxAge) {
        return Future.value(entry.catalog);
      }
    }
    // Opening the menu after tool preparation supersedes a cold probe.
    late final Future<EmployeeModelCatalog> request;
    request = Future.sync(() => load(engine)).then((catalog) {
      if (_pending[engine] == request) {
        _entries[engine] = (catalog: catalog, age: Stopwatch()..start());
      }
      return catalog;
    }).whenComplete(() {
      if (_pending[engine] == request) _pending.remove(engine);
    });
    return _pending[engine] = request;
  }

  void invalidate(String engine) {
    _entries.remove(engine);
    _pending.remove(engine);
  }

  void clear() {
    _entries.clear();
    _pending.clear();
  }
}

class EmployeeChatModelPicker extends StatefulWidget {
  const EmployeeChatModelPicker({
    super.key,
    required this.engine,
    required this.choice,
    required this.enabled,
    required this.onChanged,
    this.cache,
    this.prepareOnOpen,
    this.load = EmployeeModelCatalog.load,
  });
  final EmployeeModelMenuCache? cache;
  final String engine;
  final EmployeeModelChoice? choice;
  final bool enabled;
  final ValueChanged<EmployeeModelChoice?> onChanged;
  final Future<void> Function(String)? prepareOnOpen;
  final Future<EmployeeModelCatalog> Function(String) load;

  @override
  State<EmployeeChatModelPicker> createState() =>
      _EmployeeChatModelPickerState();
}

class _EmployeeChatModelPickerState extends State<EmployeeChatModelPicker> {
  EmployeeModelCatalog? _catalog;
  String? _error;
  int _request = 0;
  late final StreamSubscription<String> _engineChanges;

  @override
  void dispose() {
    _engineChanges.cancel();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _engineChanges = ModelServiceUsage.engineChanges.listen((engine) {
      if (!mounted || engine != widget.engine) return;
      widget.cache?.invalidate(engine);
      _catalog = null;
      _load();
    });
    _catalog = widget.cache?.peek(widget.engine);
    _load();
  }

  @override
  void didUpdateWidget(EmployeeChatModelPicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.engine != widget.engine || oldWidget.cache != widget.cache) {
      _catalog = widget.cache?.peek(widget.engine);
      _load();
    }
  }

  Future<void> _load({bool opened = false}) async {
    final request = ++_request;
    setState(() {
      _error = null;
    });
    try {
      if (opened) await widget.prepareOnOpen?.call(widget.engine);
      if (!mounted || request != _request) return;
      final catalog = await (widget.cache?.read(
            widget.engine,
            widget.load,
            refresh: opened,
          ) ??
          widget.load(widget.engine));
      if (mounted && request == _request) {
        setState(() => _catalog = catalog);
        final choice = widget.choice;
        if (choice != null && !catalog.contains(choice)) widget.onChanged(null);
      }
    } catch (error) {
      if (mounted && request == _request) {
        setState(() {
          // A failed background refresh shouldn't blank a previously usable
          // label. Explicit menu opens still surface errors and allow retry.
          if (opened) _catalog = null;
          _error =
              error is LocalModelException ? error.message : '读取模型失败，重新打开可重试';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final choice = widget.choice;
    final catalog = _catalog;
    final selectedId = catalog?.resolve(choice);
    final label = catalog?.models[selectedId] ??
        (_error != null
            ? '读取模型失败'
            : catalog == null
                ? '正在读取模型…'
                : '暂无可选模型');
    return MenuAnchor(
      onOpen: () => _load(opened: true),
      menuChildren: [
        if (catalog == null || catalog.models.isEmpty)
          Padding(
            padding: const EdgeInsets.all(14),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 260),
              child: Text(
                _error ?? (catalog == null ? '正在读取模型…' : '当前服务没有可选的文本模型'),
              ),
            ),
          )
        else ...[
          for (final entry in catalog.models.entries)
            MenuItemButton(
              onPressed: () => widget.onChanged((
                source: catalog.source,
                id: entry.key,
                label: entry.value,
              )),
              trailingIcon: selectedId == entry.key
                  ? const Icon(Icons.check, size: 16)
                  : null,
              child: Tooltip(message: entry.key, child: Text(entry.value)),
            ),
        ],
      ],
      builder: (context, menu, _) => TextButton(
        onPressed: widget.enabled
            ? () => menu.isOpen ? menu.close() : menu.open()
            : null,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
            const SizedBox(width: 4),
            const Icon(Icons.expand_more, size: 16),
          ],
        ),
      ),
    );
  }
}
