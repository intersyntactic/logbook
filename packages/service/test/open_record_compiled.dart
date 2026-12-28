/// Opens a record as the service does and adds one entry, for the tests
/// that a compiled build names the service's code. Argument: the record's
/// directory. Prints the code hash it opened with, or, when it would not
/// open, `null` and what starting the service on it throws.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:is_logbook_service/is_logbook_service.dart';

Future<void> main(List<String> args) async {
  final record = LogbookService.openRecord(Directory(args[0]));
  if (record == null) {
    stdout.writeln('null');
    try {
      await LogbookService.start(
        Directory(args[0]),
        SenderTable.parse(Uint8List(0)),
        File('${args[0]}.sock'),
      );
    } on Object catch (e) {
      stdout.writeln('$e');
    }
    return;
  }
  record.add(Uint8List.fromList('compiled'.codeUnits));
  stdout.writeln(record.codeHash.hex);
  record.close();
}
