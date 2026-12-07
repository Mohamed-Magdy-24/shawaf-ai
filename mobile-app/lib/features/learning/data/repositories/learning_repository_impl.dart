import 'dart:typed_data';

import '../../../../core/network/api_client.dart';
import '../../../../core/network/media_api.dart';
import '../../domain/entities/model_status.dart';
import '../../domain/entities/review_item.dart';
import '../../domain/repositories/learning_repository.dart';

class LearningRepositoryImpl implements ILearningRepository {
  final IApiClient _apiClient;
  final MediaApi _media;

  LearningRepositoryImpl({required IApiClient apiClient, required MediaApi media})
      : _apiClient = apiClient,
        _media = media;

  @override
  Future<ReviewQueue> getReviewQueue() async {
    final response = await _apiClient.get('/api/v1/learning/review-queue');
    if (response is Map) {
      return ReviewQueue.fromJson(response.cast<String, dynamic>());
    }
    throw Exception('Invalid server response for learning review queue endpoint');
  }

  @override
  Future<void> submitReviewDecision(
    String itemId, {
    required ReviewVerdict verdict,
    String? correctedClass,
  }) async {
    await _apiClient.post(
      '/api/v1/learning/review-queue/$itemId/decision',
      body: {
        'verdict': verdict.name,
        if (correctedClass != null) 'corrected_class': correctedClass,
      },
    );
  }

  @override
  Future<ModelStatus> getModelStatus() async {
    final response = await _apiClient.get('/api/v1/learning/model-status');
    if (response is Map) {
      return ModelStatus.fromJson(response.cast<String, dynamic>());
    }
    throw Exception('Invalid server response for learning model status endpoint');
  }

  @override
  Future<Uint8List> getReviewSnapshot(String itemId) =>
      _media.getBytes('/api/v1/learning/review-queue/$itemId/snapshot');
}
