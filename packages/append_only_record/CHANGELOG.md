## 0.1.0

- The append-only record, split out of is_logbook 0.17.4 so a program can
  keep one without the logbook service. `AppendOnlyRecord`, `RecordEntry`,
  `RecordCheck` (`Intact`, `Broken`, `NoRecord`), `CorruptObject`, the code
  hash (`codeHash`, `CodeFolder`, `measuredCodeHash`) and `syncToDisk`. The
  bytes on disk are as is_logbook 0.17.4 writes them: a logbook it wrote
  checks intact here, with the same head.
- `AppendOnlyRecord.open` takes the folders, define and built value of the
  program writing through it, and always adds this package's and
  `is_content_id`'s `lib/`: every entry names the code that decided its
  bytes, and no writer can leave the record's own code out.
  `AppendOnlyRecord.measuredCode` gives the hash for a program's
  `code_hash` command.
