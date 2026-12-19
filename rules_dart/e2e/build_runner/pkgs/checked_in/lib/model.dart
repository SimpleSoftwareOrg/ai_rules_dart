import 'package:json_annotation/json_annotation.dart';

part 'model.g.dart';

@JsonSerializable()
class CheckedInModel {
  CheckedInModel({required this.id, required this.name});

  factory CheckedInModel.fromJson(Map<String, dynamic> json) =>
      _$CheckedInModelFromJson(json);

  final int id;
  final String name;

  Map<String, dynamic> toJson() => _$CheckedInModelToJson(this);
}
