import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/custom_category.dart';
import '../models/enums.dart';
import '../utils/constants.dart';

/// Service for managing custom categories
class CustomCategoryService {
  factory CustomCategoryService() => _instance;
  CustomCategoryService._();
  static final CustomCategoryService _instance = CustomCategoryService._();

  Box<CustomCategory>? _categoryBox;
  final _uuid = const Uuid();

  /// Initialize the service
  Future<void> initialize() async {
    _categoryBox = await Hive.openBox<CustomCategory>(
      AppConstants.customCategoriesBox,
    );
  }

  @visibleForTesting
  // ignore: use_setters_to_change_properties
  void debugSetBox(Box<CustomCategory>? box) => _categoryBox = box;

  /// Write a category as received from sync — no `updatedAt` stamp, so the
  /// remote change time is kept.
  Future<void> putFromSync(CustomCategory category) async {
    await _categoryBox?.put(category.id, category);
  }

  /// Remove a category because sync said so (deleted elsewhere, or it
  /// belongs to another account).
  Future<void> deleteFromSync(String id) async {
    await _categoryBox?.delete(id);
  }

  /// Get all custom categories
  List<CustomCategory> getAllCustomCategories() {
    if (_categoryBox == null) return [];
    final categories = _categoryBox!.values.toList()
      ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder));
    return categories;
  }

  /// Get custom category by ID
  CustomCategory? getCategoryById(String id) {
    return _categoryBox?.get(id);
  }

  /// Add a new custom category
  Future<CustomCategory> addCategory({
    required String name,
    required String icon,
    bool isEmoji = true,
    String? colorHex,
  }) async {
    final category = CustomCategory(
      id: _uuid.v4(),
      name: name,
      icon: icon,
      isEmoji: isEmoji,
      colorHex: colorHex,
      sortOrder: getAllCustomCategories().length,
      updatedAt: DateTime.now(),
    );

    await _categoryBox?.put(category.id, category);
    return category;
  }

  /// Update an existing category
  Future<void> updateCategory(CustomCategory category) async {
    category.updatedAt = DateTime.now();
    await _categoryBox?.put(category.id, category);
  }

  /// Delete a category
  Future<void> deleteCategory(String id) async {
    await _categoryBox?.delete(id);
  }

  Future<void> deleteAll() async {
    await _categoryBox?.clear();
  }

  /// Reorder categories
  Future<void> reorderCategories(List<String> categoryIds) async {
    for (int i = 0; i < categoryIds.length; i++) {
      final category = getCategoryById(categoryIds[i]);
      if (category != null) {
        await updateCategory(category.copyWith(sortOrder: i));
      }
    }
  }

  /// Get all unified categories (enum + custom)
  List<UnifiedCategory> getAllUnifiedCategories() {
    final List<UnifiedCategory> unified = [];

    // Add built-in categories first
    for (final enumCategory in SubscriptionCategory.values) {
      unified.add(UnifiedCategory.fromEnum(enumCategory));
    }

    // Add custom categories
    final customs = getAllCustomCategories();
    for (var i = 0; i < customs.length; i++) {
      unified.add(UnifiedCategory.fromCustom(customs[i], order: i));
    }

    return unified;
  }

  /// Get unified category by ID
  UnifiedCategory? getUnifiedCategoryById(String id, {bool isCustom = false}) {
    if (isCustom) {
      final custom = getCategoryById(id);
      if (custom != null) {
        final order = getAllCustomCategories().indexWhere((c) => c.id == id);
        return UnifiedCategory.fromCustom(custom, order: order < 0 ? 0 : order);
      }
    } else {
      // Try to match enum category
      try {
        final enumCategory = SubscriptionCategory.values.firstWhere(
          (e) => e.categoryName == id,
        );
        return UnifiedCategory.fromEnum(enumCategory);
      } catch (_) {
        // Not found
      }
    }
    return null;
  }

  /// Check if a category name already exists
  bool categoryNameExists(String name, {String? excludeId}) {
    // Check built-in categories
    for (final enumCategory in SubscriptionCategory.values) {
      if (enumCategory.displayName.toLowerCase() == name.toLowerCase()) {
        return true;
      }
    }

    // Check custom categories
    for (final custom in getAllCustomCategories()) {
      if (custom.name.toLowerCase() == name.toLowerCase() &&
          custom.id != excludeId) {
        return true;
      }
    }

    return false;
  }

  /// Watch for changes
  Stream<BoxEvent>? watchCategories() {
    return _categoryBox?.watch();
  }

  /// Close the service
  Future<void> close() async {
    await _categoryBox?.close();
  }
}
