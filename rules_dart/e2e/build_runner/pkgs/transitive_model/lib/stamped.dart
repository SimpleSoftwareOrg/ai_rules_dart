import 'package:json_annotation/json_annotation.dart';
import 'package:transitive_mid/mid.dart';

part 'stamped.g.dart';

@JsonSerializable()
class Stamped {
  Stamped(this.stamp);

  factory Stamped.fromJson(Map<String, dynamic> json) =>
      _$StampedFromJson(json);

  final Stamp stamp;

  Map<String, dynamic> toJson() => _$StampedToJson(this);
}
