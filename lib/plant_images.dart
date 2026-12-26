// Generated from image-library/index.csv — images embedded (compressed JPEG, base64).
import 'dart:convert';
import 'dart:typed_data';
import 'plant_images_part0.dart';
import 'plant_images_part1.dart';
import 'plant_images_part2.dart';
import 'plant_images_part3.dart';
import 'plant_images_part4.dart';
import 'plant_images_part5.dart';
import 'plant_images_part6.dart';
import 'plant_images_part7.dart';
import 'plant_images_part8.dart';
import 'plant_images_part9.dart';
import 'plant_images_part15.dart';
import 'plant_images_part16.dart';
import 'plant_images_part17.dart';
import 'plant_images_part14.dart';
import 'plant_images_part13.dart';
import 'plant_images_part12.dart';
import 'plant_images_part11.dart';
import 'plant_images_part10.dart';

class PlantImage {
  final String plant; final String condition; final String author;
  final String license; final String source; final String sourcePage;
  final String _b64;
  const PlantImage(this.plant,this.condition,this.author,this.license,this.source,this.sourcePage,this._b64);
  Uint8List get bytes => base64Decode(_b64);
}

final plantImages = <PlantImage>[...plantImagesPart16, ...plantImagesPart17, ...plantImagesPart0, ...plantImagesPart1, ...plantImagesPart2, ...plantImagesPart3, ...plantImagesPart4, ...plantImagesPart5, ...plantImagesPart6, ...plantImagesPart7, ...plantImagesPart8, ...plantImagesPart9, ...plantImagesPart10, ...plantImagesPart11, ...plantImagesPart12, ...plantImagesPart13, ...plantImagesPart14, ...plantImagesPart15];

const plantImageAliases = <String, List<String>>{
  'البرسيم': ['البرسيم المصري'],
  'دوار الشمس': ['عباد الشمس'],
  'الموالح': ['البرتقال', 'اليوسفي', 'الليمون', 'الجريب فروت'],
  'الريحان للزينة': ['الريحان'],
  'النعناع للزينة': ['النعناع'],
};
List<PlantImage> imagesForPlant(String name) {
  final names = plantImageAliases[name] ?? [name];
  return plantImages.where((i) => names.contains(i.plant)).toList();
}
