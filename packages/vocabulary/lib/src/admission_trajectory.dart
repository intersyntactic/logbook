import 'dart:convert';
import 'dart:typed_data';

import 'package:checked_json/checked_json.dart';
import 'package:is_content_id/is_content_id.dart';

import 'kind.dart';

/// What the logbook reads in the body of a [Kind.eventAdmittedToMission]
/// entry, an admission: the entry it admits, its [event], and which
/// trajectory it admits it to. Every other field is the docking station's.
///
/// The docking station writes these fields with [toFields] and the logbook
/// reads them with [parse], so the two cannot disagree on them.
sealed class AdmissionTrajectory {
  const AdmissionTrajectory._(this.event);

  /// The entry this admits.
  final ObjectId event;

  static const _event = 'event';
  static const _startsTrajectory = 'startsTrajectory';
  static const _trajectory = 'trajectory';

  /// The trajectory [admission], the entry whose body this is, admits
  /// [event] to; null when it admits it to none.
  ObjectId? trajectoryOf(ObjectId admission);

  /// The fields that say this, for the docking station's JSON body.
  Map<String, Object> toFields();

  /// The admission [body] writes; null unless it is a JSON object with an
  /// entry's id in `event`, and at most one of `startsTrajectory`, which is
  /// `true`, and `trajectory`, a trajectory's id. Fields it does not know
  /// are allowed. A lone surrogate or noncharacter in them does not refuse
  /// it; a key named twice does.
  static AdmissionTrajectory? parse(Uint8List body) {
    try {
      return fromJson(
        JsonObject.decodeReplacingNonInterchangeCharacters(utf8.decode(body)),
      );
    } on FormatException {
      return null;
    }
  }

  /// [json] read as [parse] reads a body.
  static AdmissionTrajectory? fromJson(JsonObject json) {
    final event = _id(json.raw(_event));
    if (event == null) return null;
    return switch ((json.has(_startsTrajectory), json.has(_trajectory))) {
      (true, true) => null,
      (true, false) =>
        json.raw(_startsTrajectory) == true
            ? AdmissionStartsTrajectory(event)
            : null,
      (false, true) => switch (_id(json.raw(_trajectory))) {
        final trajectory? => AdmissionToTrajectory(event, trajectory),
        null => null,
      },
      (false, false) => AdmissionToNoTrajectory(event),
    };
  }

  static ObjectId? _id(Object? value) => switch (value) {
    final String hex => ObjectId.parse(hex),
    _ => null,
  };
}

/// An admission that starts a trajectory, whose id is the admission's own.
final class AdmissionStartsTrajectory extends AdmissionTrajectory {
  const AdmissionStartsTrajectory(super.event) : super._();

  @override
  ObjectId trajectoryOf(ObjectId admission) => admission;

  @override
  Map<String, Object> toFields() => {
    AdmissionTrajectory._event: event.hex,
    AdmissionTrajectory._startsTrajectory: true,
  };
}

/// An admission to [trajectory], which an earlier admission started.
final class AdmissionToTrajectory extends AdmissionTrajectory {
  const AdmissionToTrajectory(super.event, this.trajectory) : super._();

  final ObjectId trajectory;

  @override
  ObjectId trajectoryOf(ObjectId admission) => trajectory;

  @override
  Map<String, Object> toFields() => {
    AdmissionTrajectory._event: event.hex,
    AdmissionTrajectory._trajectory: trajectory.hex,
  };
}

/// An admission to a mission and none of its trajectories, as when someone
/// joins its conversation.
final class AdmissionToNoTrajectory extends AdmissionTrajectory {
  const AdmissionToNoTrajectory(super.event) : super._();

  @override
  ObjectId? trajectoryOf(ObjectId admission) => null;

  @override
  Map<String, Object> toFields() => {AdmissionTrajectory._event: event.hex};
}
