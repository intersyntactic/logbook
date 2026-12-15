/// Connects to a Unix socket and holds the connection until killed, for the
/// test that reads a real peer's pidfd and cgroup. Argument: the socket's
/// path.
library;

import 'dart:io';

Future<void> main(List<String> args) async {
  final socket = await Socket.connect(
    InternetAddress(args[0], type: InternetAddressType.unix),
    0,
  );
  // A pending timer keeps the process alive; holding [socket] alone does not.
  await Future<void>.delayed(const Duration(days: 1));
  socket.destroy();
}
