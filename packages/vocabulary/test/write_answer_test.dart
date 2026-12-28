import 'package:is_content_id/is_content_id.dart';
import 'package:is_logbook_vocabulary/is_logbook_vocabulary.dart';
import 'package:test/test.dart';

void main() {
  final a = 'a' * 64;
  final b = 'b' * 64;
  final idA = ObjectId.parse(a)!;
  final idB = ObjectId.parse(b)!;
  final turn = Kind.parse('turn')!;

  // Every line the service writes, as it writes it, and what it reads as.
  final table = <String, WriteAnswer>{
    'ok $a': EntryAdded(idA),
    'failed No space left on device': WriteFailure('No space left on device'),
    'failed ': WriteFailure(''),
    'refused too-large': const RefusedWithoutDetail(
      RefusalWithoutDetail.tooLarge,
    ),
    'refused no-header': const RefusedWithoutDetail(
      RefusalWithoutDetail.noHeader,
    ),
    'refused kind turn for user unknown: peer credentials are only read on '
        'Linux and macOS': RefusedKindForUnreadUser(
      turn,
      'peer credentials are only read on Linux and macOS',
    ),
    'refused kind turn for user 501': RefusedKindForUser(
      turn,
      UserId.parse(501)!,
    ),
    'refused kind started for user 0': RefusedKindForUser(
      Kind.started,
      UserId.parse(0)!,
    ),
    'refused kind turn for user 4294967293': RefusedKindForUser(
      turn,
      UserId.parse(4294967293)!,
    ),
    'refused duplicate $a': RefusedDuplicate(idA),
    'refused unknown $b': RefusedUnknown(idB),
    'refused not-tip $a': RefusedNotTip(idA),
    'refused hole $b': RefusedHole(idB),
    'refused reads-not-on-trajectory $a': RefusedReadsNotOnTrajectory(idA),
    'refused mission-ended-body': const RefusedWithoutDetail(
      RefusalWithoutDetail.missionEndedBody,
    ),
    'refused trajectory-closed-body': const RefusedWithoutDetail(
      RefusalWithoutDetail.trajectoryClosedBody,
    ),
    'refused event-admitted-to-mission-body': const RefusedWithoutDetail(
      RefusalWithoutDetail.eventAdmittedToMissionBody,
    ),
    'refused users-assigned-not-root': const RefusedWithoutDetail(
      RefusalWithoutDetail.usersAssignedNotRoot,
    ),
    'refused no-parent': const RefusedWithoutDetail(
      RefusalWithoutDetail.noParent,
    ),
    'refused parent-unowned': const RefusedWithoutDetail(
      RefusalWithoutDetail.parentUnowned,
    ),
    'refused not-owner': const RefusedWithoutDetail(
      RefusalWithoutDetail.notOwner,
    ),
    'refused users-assigned-body': const RefusedWithoutDetail(
      RefusalWithoutDetail.usersAssignedBody,
    ),
    'refused mission-ended $a': RefusedMissionEnded(idA),
    'refused trajectory-closed $b': RefusedTrajectoryClosed(idB),
    'refused users-assigned-again $a': RefusedUsersAssignedAgain(idA),
    'refused no-user loop_1': RefusedNoUser(UserName.parse('loop_1')!),
    'refused not-one-user suit.2': RefusedNotOneUser(UserName.parse('suit.2')!),
    'refused in-use suit-3': RefusedInUse(UserName.parse('suit-3')!),
    'refused expired': const RefusedWithoutDetail(RefusalWithoutDetail.expired),
    'refused not-yet': const RefusedWithoutDetail(RefusalWithoutDetail.notYet),
    'refused not-in-the-driver-unit': const RefusedWithoutDetail(
      RefusalWithoutDetail.notInTheDriverUnit,
    ),
    'refused taking-driver-process-alive': const RefusedWithoutDetail(
      RefusalWithoutDetail.takingDriverProcessAlive,
    ),
    'refused wrong-version': const RefusedWithoutDetail(
      RefusalWithoutDetail.wrongVersion,
    ),
    'refused decided-again $b': RefusedDecidedAgain(idB),
    'refused decision-body': const RefusedWithoutDetail(
      RefusalWithoutDetail.decisionBody,
    ),
    'refused outcome-not-root': const RefusedWithoutDetail(
      RefusalWithoutDetail.outcomeNotRoot,
    ),
    'refused decision-not-root': const RefusedWithoutDetail(
      RefusalWithoutDetail.decisionNotRoot,
    ),
    'refused driver-line': const RefusedWithoutDetail(
      RefusalWithoutDetail.driverLine,
    ),
    'refused not-a-user-of-the-driver': const RefusedWithoutDetail(
      RefusalWithoutDetail.notAUserOfTheDriver,
    ),
    'refused take-body': const RefusedWithoutDetail(
      RefusalWithoutDetail.takeBody,
    ),
    'refused take-user-not-sender': const RefusedWithoutDetail(
      RefusalWithoutDetail.takeUserNotSender,
    ),
    'refused driver-version-expected-body': const RefusedWithoutDetail(
      RefusalWithoutDetail.driverVersionExpectedBody,
    ),
    'refused live-text-not-on-an-allow': const RefusedWithoutDetail(
      RefusalWithoutDetail.liveTextNotOnAnAllow,
    ),
    'refused live-text-request': const RefusedWithoutDetail(
      RefusalWithoutDetail.liveTextRequest,
    ),
    'refused kind-may-not-be-root': const RefusedWithoutDetail(
      RefusalWithoutDetail.kindMayNotBeRoot,
    ),
    'refused kind-may-not-follow': const RefusedWithoutDetail(
      RefusalWithoutDetail.kindMayNotFollow,
    ),
    'refused once-kind-again': const RefusedWithoutDetail(
      RefusalWithoutDetail.onceKindAgain,
    ),
  };

  group('WriteAnswer', () {
    test('writes each answer as the line the service writes', () {
      for (final MapEntry(key: line, value: answer) in table.entries) {
        expect(answer.toLine(), line);
      }
    });

    test('reads each line back as its answer', () {
      for (final MapEntry(key: line, value: answer) in table.entries) {
        final read = WriteAnswer.parse(line);
        expect(read, answer, reason: line);
        expect(read.runtimeType, answer.runtimeType, reason: line);
      }
    });

    test('the table has every reason without detail', () {
      final inTable = {
        for (final answer in table.values)
          if (answer case RefusedWithoutDetail(:final reason)) reason,
      };
      expect(inTable, RefusalWithoutDetail.values.toSet());
    });

    test('reads the fields each answer carries', () {
      expect(
        WriteAnswer.parse('refused not-tip $a'),
        isA<RefusedNotTip>().having((r) => r.tip, 'tip', idA),
      );
      expect(
        WriteAnswer.parse('refused kind turn for user 4294967293'),
        isA<RefusedKindForUser>()
            .having((r) => r.kind, 'kind', turn)
            .having((r) => r.user, 'user', UserId.parse(4294967293)),
      );
      expect(
        WriteAnswer.parse('refused kind turn for user unknown: no: x'),
        isA<RefusedKindForUnreadUser>().having(
          (r) => r.whyUnread,
          'whyUnread',
          'no: x',
        ),
      );
      expect(
        WriteAnswer.parse('failed a  b '),
        isA<WriteFailure>().having((f) => f.why, 'why', 'a  b '),
      );
    });

    test('free text is put on one line when the answer is built', () {
      final failed = WriteFailure('disk\r\nfull\n');
      expect(failed.toLine(), 'failed disk  full ');
      expect(WriteAnswer.parse(failed.toLine()), failed);
      final unread = RefusedKindForUnreadUser(turn, 'a\nb');
      expect(unread.toLine(), 'refused kind turn for user unknown: a b');
      expect(WriteAnswer.parse(unread.toLine()), unread);
    });

    test('equal answers are equal, different ones are not', () {
      expect(RefusedDuplicate(idA), RefusedDuplicate(idA));
      expect(RefusedDuplicate(idA).hashCode, RefusedDuplicate(idA).hashCode);
      expect(RefusedDuplicate(idA), isNot(RefusedDuplicate(idB)));
      expect(RefusedDuplicate(idA), isNot(RefusedUnknown(idA)));
    });

    test('refuses a line the service never writes', () {
      for (final bad in [
        '',
        'ok',
        'ok ',
        'ok ${a.toUpperCase()}',
        'ok ${a}0',
        'ok $a ',
        'ok $a\n',
        'failed',
        'failed a\nb',
        'refused',
        'refused ',
        'refused something-new',
        'refused too-large ',
        'refused expired $a',
        'refused duplicate',
        'refused duplicate ',
        'refused duplicate xyz',
        'refused not-tip $a $a',
        'refused decided-again',
        'refused once-kind-again $a',
        'refused kind-may-not-follow ',
        'refused kind-may-not-follow turn',
        'refused kind-may-not-be-root turn',
        'refused no-user',
        'refused no-user ',
        'refused no-user two words',
        'refused in-use \t',
        'refused kind',
        'refused kind turn',
        'refused kind turn for',
        'refused kind turn for user',
        'refused kind turn for user ',
        'refused kind tu/rn for user 501',
        'refused kind - for user 501',
        'refused kind turn for user 0501',
        'refused kind turn for user -1',
        'refused kind turn for user 4294967296',
        'refused kind turn for user alice',
        'refused kind turn  for user 501',
        'Refused too-large',
        'OK $a',
      ]) {
        expect(WriteAnswer.parse(bad), isNull, reason: bad);
      }
    });

    test('only a refusal the same request can outwait is retried later', () {
      final retried = {
        for (final MapEntry(key: line, value: answer) in table.entries)
          if (answer case WriteRefusal(retryLater: true)) line,
      };
      expect(retried, {
        'refused taking-driver-process-alive',
        'refused not-yet',
        'refused hole $b',
      });
    });

    test('a for-user line naming a user the kernel does not know is no '
        'answer', () {
      for (final uid in [65534, 4294967294, 4294967295, 4294967296]) {
        expect(
          WriteAnswer.parse('refused kind turn for user $uid'),
          isNull,
          reason: '$uid',
        );
      }
    });

    group('UserId.parse', () {
      test('takes an ordinary uid and root', () {
        expect(UserId.parse(501)?.number, 501);
        expect(UserId.parse(0)?.number, 0);
      });

      test('refuses the overflow uid, nobody and (uid_t)-1', () {
        expect(UserId.parse(65534), isNull);
        expect(UserId.parse(4294967294), isNull);
        expect(UserId.parse(4294967295), isNull);
      });

      test('refuses numbers outside uid_t', () {
        expect(UserId.parse(-1), isNull);
        expect(UserId.parse(-2), isNull);
        expect(UserId.parse(4294967296), isNull);
      });
    });

    test('a user name is one word', () {
      for (final bad in ['', 'a b', 'a\nb', ' ', 'a\t', 'a\r']) {
        expect(UserName.parse(bad), isNull, reason: bad);
      }
      expect(UserName.parse('loop-1'), UserName.parse('loop-1'));
      expect(UserName.parse('loop-1')!.wire, 'loop-1');
    });

    // A new case breaks every switch that names each case, as
    // is_logbook_client's does, so it ships as a minor release
    // (0.2.x -> 0.3.0), never a patch. This test fails to compile until
    // the case is added here.
    test('a switch over an answer names every case', () {
      String describe(WriteAnswer answer) => switch (answer) {
        EntryAdded() => 'added',
        WriteFailure() => 'failed',
        RefusedWithoutDetail() ||
        RefusedKindForUnreadUser() ||
        RefusedKindForUser() ||
        RefusedDuplicate() ||
        RefusedUnknown() ||
        RefusedNotTip() ||
        RefusedHole() ||
        RefusedReadsNotOnTrajectory() ||
        RefusedMissionEnded() ||
        RefusedTrajectoryClosed() ||
        RefusedUsersAssignedAgain() ||
        RefusedDecidedAgain() ||
        RefusedNoUser() ||
        RefusedNotOneUser() ||
        RefusedInUse() => 'refused',
      };
      expect(describe(EntryAdded(idA)), 'added');
    });

    // A new reason fails to compile here. Dependents don't switch over
    // reasons case by case, so it ships as a patch (see the README).
    test('a switch over a reason without detail names every reason', () {
      bool isTake(RefusalWithoutDetail reason) => switch (reason) {
        RefusalWithoutDetail.expired ||
        RefusalWithoutDetail.notYet ||
        RefusalWithoutDetail.notInTheDriverUnit ||
        RefusalWithoutDetail.takingDriverProcessAlive ||
        RefusalWithoutDetail.wrongVersion ||
        RefusalWithoutDetail.notAUserOfTheDriver ||
        RefusalWithoutDetail.takeBody ||
        RefusalWithoutDetail.takeUserNotSender => true,
        RefusalWithoutDetail.tooLarge ||
        RefusalWithoutDetail.noHeader ||
        RefusalWithoutDetail.missionEndedBody ||
        RefusalWithoutDetail.trajectoryClosedBody ||
        RefusalWithoutDetail.eventAdmittedToMissionBody ||
        RefusalWithoutDetail.usersAssignedNotRoot ||
        RefusalWithoutDetail.noParent ||
        RefusalWithoutDetail.parentUnowned ||
        RefusalWithoutDetail.notOwner ||
        RefusalWithoutDetail.usersAssignedBody ||
        RefusalWithoutDetail.decisionBody ||
        RefusalWithoutDetail.outcomeNotRoot ||
        RefusalWithoutDetail.decisionNotRoot ||
        RefusalWithoutDetail.driverLine ||
        RefusalWithoutDetail.kindMayNotBeRoot ||
        RefusalWithoutDetail.kindMayNotFollow ||
        RefusalWithoutDetail.onceKindAgain ||
        RefusalWithoutDetail.driverVersionExpectedBody ||
        RefusalWithoutDetail.liveTextNotOnAnAllow ||
        RefusalWithoutDetail.liveTextRequest => false,
      };
      expect(isTake(RefusalWithoutDetail.expired), isTrue);
    });
  });
}
