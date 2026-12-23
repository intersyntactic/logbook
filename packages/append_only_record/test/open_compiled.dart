/// Opens a record and adds one entry, for the tests that a compiled build
/// names its code. Argument: the record's directory. Prints the code hash
/// the record opened with, or `null` when it would not open.
library;

import 'dart:io';
import 'dart:typed_data';

import 'test_writer.dart';

void main(List<String> args) {
  final record = openForTest(Directory(args[0]));
  if (record == null) {
    stdout.writeln('null');
    return;
  }
  record.add(Uint8List.fromList('compiled'.codeUnits));
  stdout.writeln(record.codeHash.hex);
  record.close();
}
