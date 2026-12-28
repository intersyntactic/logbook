/// The writer the tests open records as: a program naming no folders of its
/// own, so its code hash covers this package's and `is_content_id`'s alone.
library;

import 'dart:io';

import 'package:is_append_only_record/is_append_only_record.dart';
import 'package:is_content_id/is_content_id.dart';

/// The define a compiled test program is given its code hash in.
const testDefine = 'is_append_only_record_test.code';

const _built = String.fromEnvironment(testDefine);

/// [AppendOnlyRecord.open] of [dir] as the tests' writer.
AppendOnlyRecord? openForTest(
  Directory dir, {
  void Function(FileSystemEntity entity) syncToDisk = syncToDisk,
}) => AppendOnlyRecord.open(
  dir,
  writersFolders: const [],
  define: testDefine,
  built: _built,
  syncToDisk: syncToDisk,
);

/// The code hash the tests' writer names, from the source on disk now.
FileSetId? testCode() => AppendOnlyRecord.measuredCode(const []);
