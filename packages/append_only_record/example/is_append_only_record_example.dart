import 'dart:convert';
import 'dart:io';

import 'package:is_append_only_record/is_append_only_record.dart';

void main() {
  final dir = Directory.systemTemp.createTempSync('record');
  final record = AppendOnlyRecord.open(
    dir,
    writersFolders: [CodeFolder.under('is_append_only_record', 'example')],
    define: 'is_append_only_record_example.code',
    built: const String.fromEnvironment('is_append_only_record_example.code'),
  );
  if (record == null) {
    print('this build has no source for the record to hash');
    return;
  }
  final checked = record.approved().contains(record.codeHash);
  print('code ${record.codeHash} is ${checked ? 'approved' : 'unreviewed'}');

  final id = record.add(utf8.encode('hello'));
  print('stored as $id');
  print('read back: ${utf8.decode(record.get(id)!)}');
  print('record intact: ${record.check() is Intact}');
  record.close();
}
