import 'package:flutter/material.dart';

import '../data/update.dart';
import '../data/words.dart';
import 'app.dart';

/// A new version is out: what's in it, and getting it.
Future<void> showUpdate(BuildContext context) {
  final u = Services.of(context).updater;
  final r = u.release;
  if (r == null) return Future.value();
  return showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text('Duotone ${r.version}'),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(r.notes.isEmpty ? tr('settings-whats-new-in', {'version': r.version}) : r.notes),
          const SizedBox(height: 16),
          const UpdateStatus(quiet: true),
        ],
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(tr('ui-close'))), const UpdateButton()],
    ),
  );
}

/// How the update stands, and what can be done now. [quiet]: only while something goes on.
class UpdateStatus extends StatelessWidget {
  const UpdateStatus({super.key, this.quiet = false});
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final u = Services.of(context).updater;
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        final text = switch (u.state) {
          UpdateState.idle => tr('settings-version', {'version': u.version}),
          UpdateState.checking => tr('settings-checking-for-updates'),
          UpdateState.latest => tr('settings-up-to-date', {'version': u.version}),
          UpdateState.found => tr('settings-whats-new-in', {'version': u.release!.version}),
          UpdateState.downloading => tr('settings-update-downloading', {
            'version': u.release!.version,
            'percent': u.percent,
          }),
          UpdateState.failed => tr('settings-update-failed', {'error': u.error}),
        };
        final loading = u.state == UpdateState.downloading;
        if (quiet && !loading && u.state != UpdateState.failed) return const SizedBox.shrink();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(text, style: const TextStyle(fontSize: 13)),
            if (loading)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: LinearProgressIndicator(value: u.percent / 100),
              ),
            if (!quiet) const Padding(padding: EdgeInsets.only(top: 10), child: UpdateButton()),
          ],
        );
      },
    );
  }
}

/// Gets the new version, or looks for one.
class UpdateButton extends StatelessWidget {
  const UpdateButton({super.key});

  @override
  Widget build(BuildContext context) {
    final u = Services.of(context).updater;
    return ListenableBuilder(
      listenable: u,
      builder: (context, _) {
        final busy = u.state == UpdateState.checking || u.state == UpdateState.downloading;
        final there = u.release != null;
        return FilledButton(
          onPressed: busy ? null : (there ? u.install : u.check),
          child: Text(tr(there ? 'settings-download' : 'settings-check-now')),
        );
      },
    );
  }
}
