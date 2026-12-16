# logbook

The is_logbook service, its client and its vocabulary, as one pub
workspace. Each package is published to pub.dev on its own, under its own
name, and tagged `<package>-v<version>`.

| Folder | Package | What it is |
|---|---|---|
| [packages/service](packages/service) | [is_logbook](https://pub.dev/packages/is_logbook) | The add-only logbook and the service that keeps it |
| [packages/client](packages/client) | [is_logbook_client](https://pub.dev/packages/is_logbook_client) | Reads and writes a running service over its Unix sockets |
| [packages/vocabulary](packages/vocabulary) | [is_logbook_vocabulary](https://pub.dev/packages/is_logbook_vocabulary) | The entry's types, kinds and wire answers; no I/O. Formerly is_logbook_format |

`dart pub get` at the root resolves all three together, so a change to the
vocabulary, the client and the service lands in one pull request. Run
`dart analyze` and `dart test` from inside a package: the tests find their
fixtures relative to it, and the lint plugin reports only there.

The client and format histories came across with `git subtree`; their
original repositories now point here.
