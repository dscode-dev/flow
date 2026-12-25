import 'package:flutter/material.dart';

import '../../domain/experience_time.dart';

/// Date and time in the zone of the event. Skipped times are refused and
/// repeated ones ask which of the two, as daylight saving changes require.
Future<DateTime?> pickEventInstant(
  BuildContext context, {
  required DateTime current,
  required String zone,
  required void Function(String message) notice,
}) async {
  final local = ExperienceTime.local(current, zone);
  final date = await showDatePicker(
    context: context,
    initialDate: DateTime(local.year, local.month, local.day),
    firstDate: DateTime(1970),
    lastDate: DateTime(2100),
  );
  if (date == null || !context.mounted) return null;
  final time = await showTimePicker(
    context: context,
    initialTime: TimeOfDay(hour: local.hour, minute: local.minute),
  );
  if (time == null || !context.mounted) return null;
  final candidates = ExperienceTime.candidates(
    zone,
    DateTime.utc(date.year, date.month, date.day, time.hour, time.minute),
  );
  if (candidates.isEmpty) {
    notice(
      'Este horário não existe nesse fuso por uma mudança de horário de verão. Escolha outro horário.',
    );
    return null;
  }
  if (candidates.length == 1) return candidates.single;
  return showDialog<DateTime>(
    context: context,
    builder: (context) => SimpleDialog(
      title: const Text('Este horário acontece duas vezes'),
      children: [
        const Padding(
          padding: EdgeInsets.all(16),
          child: Text(
            'Escolha o instante desejado. Nenhuma opção foi selecionada automaticamente.',
          ),
        ),
        for (final candidate in candidates)
          SimpleDialogOption(
            onPressed: () => Navigator.pop(context, candidate),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '${ExperienceTime.local(candidate, zone).timeZoneName} · ${candidate.toIso8601String()}',
              ),
            ),
          ),
      ],
    ),
  );
}
