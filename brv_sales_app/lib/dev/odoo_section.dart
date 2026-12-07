import 'package:flutter/material.dart';
import '../fmt.dart';
import '../net.dart';
import '../ui.dart';
import 'dev_app.dart';

/// BRV Licence > Odoo: the clients' Odoo systems (Access Timeout Controller > Remote Instances).
/// Switch a system OFF now (users see the lock page with the reason), OFF on a date (daily reminder
/// popup before, works until then) or back ON. The app only talks to BRV Cloud; BRV Cloud talks to Odoo.
class OdooSection extends StatefulWidget {
  final Widget header;
  const OdooSection({super.key, required this.header});
  @override
  State<OdooSection> createState() => OdooSectionState();
}

class OdooSectionState extends State<OdooSection> {
  List<Map<String, dynamic>> _rows = [];
  String _error = '';
  bool _loading = true;
  final Set<int> _busy = {};

  @override
  void initState() {
    super.initState();
    load(refresh: true);
  }

  Future<void> load({bool refresh = false}) async {
    setState(() => _loading = true);
    try {
      final r = await Dev.call('GET', '/odoo${refresh ? '?refresh=1' : ''}', timeoutSec: refresh ? 100 : 25);
      _rows = ((r['instances'] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();
      _error = '';
    } on NetError catch (e) {
      _error = e.message;
    }
    if (mounted) setState(() => _loading = false);
  }

  void _put(Map<String, dynamic>? inst) {
    if (inst == null) return;
    final i = _rows.indexWhere((x) => x['id'] == inst['id']);
    if (i >= 0) _rows[i] = inst;
  }

  Future<void> _call(int id, Future<Map<String, dynamic>> Function() f, String done) async {
    setState(() => _busy.add(id));
    try {
      final r = await f();
      if (r['instance'] is Map) _put(Map<String, dynamic>.from(r['instance'] as Map));
      if (mounted) toast(context, done);
    } on NetError catch (e) {
      if (e.body['instance'] is Map) _put(Map<String, dynamic>.from(e.body['instance'] as Map));
      if (mounted) toast(context, e.message);
    }
    if (mounted) setState(() => _busy.remove(id));
  }

  Future<void> _switchOn(Map<String, dynamic> x) async {
    if (!await confirm(context, 'Switch ${x['name']} ON?', 'Users can log in again. A planned switch-off is cancelled too.', ok: 'Switch on')) return;
    final id = (x['id'] as num).toInt();
    await _call(id, () => Dev.call('POST', '/odoo/$id', body: {'on': true}, timeoutSec: 40), '${x['name']} is ON.');
  }

  Future<void> _switchOff(Map<String, dynamic> x) async {
    final req = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => _OffSheet(name: '${x['name']}'),
    );
    if (req == null) return;
    final id = (x['id'] as num).toInt();
    final later = req['off_at'] != null;
    await _call(id, () => Dev.call('POST', '/odoo/$id', body: {'on': false, ...req}, timeoutSec: 40),
        later ? '${x['name']} will switch off on ${dateText(DateTime.parse('${req['off_at']}').toLocal().toIso8601String(), time: false)}.' : '${x['name']} is OFF.');
  }

  /// A new client system. Its Odoo needs the "Access Timeout - Client" module and a Remote API Key first.
  Future<void> add() async {
    final name = TextEditingController();
    final url = TextEditingController(text: 'https://');
    final key = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add an Odoo system'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(controller: name, textCapitalization: TextCapitalization.characters, decoration: const InputDecoration(labelText: 'Client name')),
            const SizedBox(height: 8),
            TextField(controller: url, keyboardType: TextInputType.url, decoration: const InputDecoration(labelText: 'Web address', hintText: 'https://client.brvsystems.co.ke')),
            const SizedBox(height: 8),
            TextField(controller: key, obscureText: true, decoration: const InputDecoration(labelText: 'Remote API key')),
            const SizedBox(height: 10),
            const Text('The key is in the client\'s Odoo: Settings > Access Timeout (module "Access Timeout - Client").', style: muted),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), style: FilledButton.styleFrom(minimumSize: const Size(0, 42)), child: const Text('Add')),
        ],
      ),
    );
    if (ok != true) return;
    if (name.text.trim().isEmpty || url.text.trim().length < 10 || key.text.trim().isEmpty) {
      if (mounted) toast(context, 'Fill in the name, web address and key.');
      return;
    }
    try {
      final r = await Dev.call('POST', '/odoo', body: {'name': name.text.trim(), 'url': url.text.trim(), 'api_key': key.text.trim()}, timeoutSec: 40);
      if (r['instance'] is Map) _rows.add(Map<String, dynamic>.from(r['instance'] as Map));
      _rows.sort((a, b) => '${a['name']}'.toLowerCase().compareTo('${b['name']}'.toLowerCase()));
      final w = '${r['warning'] ?? ''}';
      if (mounted) toast(context, w.isEmpty ? '${name.text.trim()} added and answering.' : 'Added, but: $w');
    } on NetError catch (e) {
      if (mounted) toast(context, e.message);
    }
    if (mounted) setState(() {});
  }

  Future<void> _remove(Map<String, dynamic> x) async {
    if (!await confirm(context, 'Remove ${x['name']}?', 'It leaves this list only; its Odoo is not changed.', ok: 'Remove', danger: true)) return;
    final id = (x['id'] as num).toInt();
    try {
      await Dev.call('DELETE', '/odoo/$id');
      _rows.removeWhere((r) => r['id'] == x['id']);
      if (mounted) toast(context, 'Removed.');
    } on NetError catch (e) {
      if (mounted) toast(context, e.message);
    }
    if (mounted) setState(() {});
  }

  Future<void> _check(Map<String, dynamic> x) async {
    final id = (x['id'] as num).toInt();
    await _call(id, () => Dev.call('POST', '/odoo/$id/check', timeoutSec: 40), 'Checked ${x['name']}.');
  }

  String _synced(Object? v) {
    final t = DateTime.tryParse('${v ?? ''}'.replaceFirst(' ', 'T') + 'Z');
    return t == null ? 'never checked' : 'checked ${dateText(t.toLocal().toIso8601String())}';
  }

  void _details(Map<String, dynamic> x) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('${x['name']}', style: h(19)),
            const SizedBox(height: 4),
            Text('${x['url']}', style: muted),
            const SizedBox(height: 14),
            KV('Status', _label(x)),
            if ('${x['reason']}'.isNotEmpty) KV('Reason', '${x['reason']}'),
            if ('${x['error']}'.isNotEmpty) KV('Problem', '${x['error']}'),
            KV('Last check', _synced(x['synced'])),
            const SizedBox(height: 14),
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _check(x);
              },
              icon: const Icon(Icons.sync),
              label: const Text('Check now'),
            ),
            TextButton.icon(
              onPressed: () {
                Navigator.pop(ctx);
                _remove(x);
              },
              icon: const Icon(Icons.delete_outline, color: C.red),
              label: const Text('Remove from the list', style: TextStyle(color: C.red)),
            ),
          ]),
        ),
      ),
    );
  }

  String _label(Map<String, dynamic> x) => switch ('${x['status']}') {
        'locked' => 'OFF',
        'unlocked' => '${x['reason']}'.startsWith('Goes off') ? 'ON (switch-off planned)' : 'ON',
        'error' => 'Not reachable / refused',
        _ => 'Not checked yet',
      };

  @override
  Widget build(BuildContext context) {
    final off = _rows.where((x) => x['status'] == 'locked').length;
    final bad = _rows.where((x) => x['status'] == 'error').length;
    return RefreshIndicator(
      onRefresh: () => load(refresh: true),
      child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 90), children: [
        widget.header,
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: StatTile(dark: true, value: '${_rows.length - off}', label: 'Systems ON', progress: _rows.isEmpty ? 0 : (_rows.length - off) / _rows.length, note: 'of ${_rows.length}')),
          const SizedBox(width: 12),
          Expanded(child: StatTile(value: '$off', label: 'Switched OFF', progress: _rows.isEmpty ? 0 : off / _rows.length, note: bad > 0 ? '$bad not reachable' : 'locked', bar: C.pink)),
        ]),
        const SizedBox(height: 14),
        if (_loading && _rows.isEmpty) const Padding(padding: EdgeInsets.all(40), child: Center(child: CircularProgressIndicator())),
        if (_loading && _rows.isNotEmpty) const LinearProgressIndicator(minHeight: 2),
        if (_error.isNotEmpty) Empty(Icons.cloud_off, _error),
        if (!_loading && _error.isEmpty && _rows.isEmpty) const Empty(Icons.dns_outlined, 'No Odoo systems yet. Tap + System.'),
        for (final x in _rows) _row(x),
      ]),
    );
  }

  Widget _row(Map<String, dynamic> x) {
    final id = (x['id'] as num).toInt();
    final st = '${x['status']}';
    final on = st != 'locked';
    final busy = _busy.contains(id);
    final color = switch (st) { 'locked' => C.red, 'error' => C.amber, 'unlocked' => C.green, _ => C.muted };
    final sub = [
      _label(x),
      if ('${x['reason']}'.isNotEmpty) '${x['reason']}',
      if (st == 'error' && '${x['error']}'.isNotEmpty) '${x['error']}',
    ].join(' · ');
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: box(),
      child: ListTile(
        onTap: () => _details(x),
        leading: CircleAvatar(radius: 22, backgroundColor: color.withOpacity(0.12), child: Icon(on ? Icons.power : Icons.power_off, color: color)),
        title: Text('${x['name']}', style: const TextStyle(fontWeight: FontWeight.w700)),
        subtitle: Text(sub, maxLines: 3, overflow: TextOverflow.ellipsis),
        trailing: busy
            ? const SizedBox(width: 40, height: 24, child: Center(child: SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.4))))
            : Switch(
                value: on,
                activeColor: C.green,
                onChanged: (v) => v ? _switchOn(x) : _switchOff(x),
              ),
      ),
    );
  }
}

/// Switch-off form: now, or on a date with a reminder before.
class _OffSheet extends StatefulWidget {
  final String name;
  const _OffSheet({required this.name});
  @override
  State<_OffSheet> createState() => _OffSheetState();
}

class _OffSheetState extends State<_OffSheet> {
  final _reason = TextEditingController(text: 'Account suspended. Please contact BRV Integrated Systems.');
  final _message = TextEditingController();
  bool _later = false;
  DateTime? _date;
  int _remind = 3;

  Future<void> _pick() async {
    final now = DateTime.now();
    final d = await showDatePicker(context: context, initialDate: _date ?? now.add(const Duration(days: 7)),
        firstDate: now.add(const Duration(days: 1)), lastDate: now.add(const Duration(days: 730)));
    if (d != null) setState(() => _date = d);
  }

  void _go() {
    if (_reason.text.trim().isEmpty) return toast(context, 'Write the reason (users see it).');
    if (_later && _date == null) return toast(context, 'Choose the date.');
    Navigator.pop(context, {
      'reason': _reason.text.trim(),
      if (_message.text.trim().isNotEmpty) 'message': _message.text.trim(),
      // Off from the start of the chosen day, phone time.
      if (_later) 'off_at': DateTime(_date!.year, _date!.month, _date!.day).toUtc().toIso8601String(),
      if (_later) 'reminder_days': _remind,
    });
  }

  @override
  Widget build(BuildContext context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('Switch ${widget.name} OFF', style: h(19)),
              const SizedBox(height: 12),
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(value: false, label: Text('Now'), icon: Icon(Icons.power_off)),
                  ButtonSegment(value: true, label: Text('On a date'), icon: Icon(Icons.event)),
                ],
                selected: {_later},
                onSelectionChanged: (v) => setState(() => _later = v.first),
              ),
              const SizedBox(height: 12),
              TextField(controller: _reason, maxLines: 2, decoration: const InputDecoration(labelText: 'Reason (users see it)')),
              const SizedBox(height: 8),
              TextField(controller: _message, maxLines: 3, decoration: const InputDecoration(labelText: 'Longer message (optional)')),
              if (_later) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _pick,
                  icon: const Icon(Icons.calendar_month),
                  label: Text(_date == null ? 'Choose the switch-off date' : 'Off from ${dateText(_date!.toIso8601String(), time: false)}'),
                ),
                const SizedBox(height: 10),
                Row(children: [
                  const Expanded(child: Text('Daily reminder before (days)')),
                  IconButton(onPressed: _remind > 0 ? () => setState(() => _remind--) : null, icon: const Icon(Icons.remove_circle_outline)),
                  Text('$_remind', style: h(16)),
                  IconButton(onPressed: _remind < 30 ? () => setState(() => _remind++) : null, icon: const Icon(Icons.add_circle_outline)),
                ]),
                const Text('Until that day the system works as usual; users see a reminder popup each day before it.', style: muted),
              ] else
                const Text('Users are logged out at their next click and see the lock page with this reason. The main admin account is never locked.', style: muted),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _go,
                style: FilledButton.styleFrom(backgroundColor: C.red),
                child: Text(_later ? 'Plan the switch-off' : 'Switch off now'),
              ),
            ]),
          ),
        ),
      );
}
