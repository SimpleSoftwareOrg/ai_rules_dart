import 'package:json_annotation/json_annotation.dart';

part 'core.g.dart';

/// The field a model two packages above writes.
mixin Titled {
  String title = '';
}

/// A class with a generated part, in a package no pubspec above names.
@JsonSerializable()
class Stamp {
  Stamp(this.at);

  factory Stamp.fromJson(Map<String, dynamic> json) => _$StampFromJson(json);

  final int at;

  Map<String, dynamic> toJson() => _$StampToJson(this);
}
