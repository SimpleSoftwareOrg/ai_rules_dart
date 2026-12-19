// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'model.dart';

// **************************************************************************
// JsonSerializableGenerator
// **************************************************************************

CheckedInModel _$CheckedInModelFromJson(Map<String, dynamic> json) =>
    CheckedInModel(
      id: (json['id'] as num).toInt(),
      name: json['name'] as String,
    );

Map<String, dynamic> _$CheckedInModelToJson(CheckedInModel instance) =>
    <String, dynamic>{'id': instance.id, 'name': instance.name};
