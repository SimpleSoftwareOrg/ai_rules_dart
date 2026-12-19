import 'package:json_annotation/json_annotation.dart';

part 'extra.g.dart';

@JsonSerializable()
class Extra {
  Extra({required this.note});

  factory Extra.fromJson(Map<String, dynamic> json) => _$ExtraFromJson(json);

  final String note;

  Map<String, dynamic> toJson() => _$ExtraToJson(this);
}
