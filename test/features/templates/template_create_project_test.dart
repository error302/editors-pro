import 'package:editors_pro/core/services/engine_service.dart';
import 'package:editors_pro/core/services/project_repository.dart';
import 'package:editors_pro/data/models/project_model.dart';
import 'package:editors_pro/features/projects/providers/project_provider.dart';
import 'package:editors_pro/features/templates/providers/template_provider.dart';
import 'package:editors_pro/src/rust/api/bridge_api.dart' show ProjectInfo;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _template = TemplateData(
  id: 'tmpl-social-intro',
  name: 'Social Intro',
  description: 'Vertical intro',
  category: 'Social',
  previewPath: 'assets/templates/social_intro.png',
  placeholderCount: 4,
  durationMs: 15000,
  aspectRatio: '9:16',
  tags: ['social'],
);

void main() {
  setUp(() => EngineService.instance.dispose());

  ProviderContainer makeContainer(_FakeRepo repo) {
    final container = ProviderContainer(
      overrides: [projectRepositoryProvider.overrideWithValue(repo)],
    );
    addTearDown(container.dispose);
    return container;
  }

  void selectAndAssign(TemplateNotifier notifier) {
    notifier.selectTemplate(_template);
    notifier.assignMedia('slot-social-intro-video-1', '/media/one.mp4');
    notifier.assignMedia('slot-social-intro-video-2', '/media/two.mp4');
  }

  test(
      'template creation registers the project like normal creation and '
      'returns its ID', () async {
    final repo = _FakeRepo();
    final container = makeContainer(repo);
    final notifier = container.read(templateProvider.notifier);
    selectAndAssign(notifier);

    final projectId = await notifier.createProject();

    expect(projectId, 'template-project-1');
    expect(repo.instantiateTemplateId, 'tmpl-social-intro');
    expect(repo.instantiateAssignments, {
      'slot-social-intro-video-1': '/media/one.mp4',
      'slot-social-intro-video-2': '/media/two.mp4',
    });

    final projectState = container.read(projectProvider);
    expect(projectState.currentProject?.id, 'template-project-1');
    expect(
      projectState.currentProject?.eppFilePath,
      '/docs/projects/template-project-1.epp',
    );
    expect(
      projectState.currentProject!.mediaAssets.map((asset) => asset.id),
      ['asset-1', 'asset-2'],
    );
    expect(projectState.recentProjects.single.id, 'template-project-1');
    expect(projectState.error, isNull);

    // Persisted through the same repository primitives as normal projects.
    expect(repo.savedProjects.keys, ['template-project-1']);
    expect(
      repo.assetsByProject['template-project-1'],
      hasLength(2),
    );
    expect(repo.deleted, isEmpty);

    final templateState = container.read(templateProvider);
    expect(templateState.errorMessage, isNull);
    expect(templateState.isCreating, isFalse);
  });

  test('failed instantiation returns null, reports the error, and '
      'registers nothing', () async {
    final repo = _FakeRepo()..failInstantiate = true;
    final container = makeContainer(repo);
    final notifier = container.read(templateProvider.notifier);
    selectAndAssign(notifier);

    expect(await notifier.createProject(), isNull);

    final templateState = container.read(templateProvider);
    expect(templateState.errorMessage, contains('Could not import media'));
    expect(templateState.isCreating, isFalse);

    final projectState = container.read(projectProvider);
    expect(projectState.currentProject, isNull);
    expect(projectState.recentProjects, isEmpty);
    expect(repo.savedProjects, isEmpty);
    expect(repo.assetsByProject, isEmpty);
  });

  test('an instantiation with no imported media is never adopted', () async {
    final repo = _FakeRepo()..returnNoAssets = true;
    final container = makeContainer(repo);
    final notifier = container.read(templateProvider.notifier);
    selectAndAssign(notifier);

    expect(await notifier.createProject(), isNull);

    final templateState = container.read(templateProvider);
    expect(templateState.errorMessage, contains('imported no media'));

    final projectState = container.read(projectProvider);
    expect(projectState.currentProject, isNull);
    expect(projectState.recentProjects, isEmpty);
    expect(repo.savedProjects, isEmpty);
    // Partially created project is cleaned up, not left in the library.
    expect(repo.deleted, ['template-project-1']);
  });
}

class _FakeRepo implements ProjectRepository {
  bool failInstantiate = false;
  bool returnNoAssets = false;
  String? instantiateTemplateId;
  Map<String, String>? instantiateAssignments;
  final assetsByProject = <String, List<MediaAssetModel>>{};
  final savedProjects = <String, ProjectModel>{};
  final deleted = <String>[];

  static const _assets = [
    MediaAssetModel(
      id: 'asset-1',
      filePath: '/media/one.mp4',
      fileName: 'one.mp4',
      mediaType: MediaType.video,
      durationMs: 5000,
      width: 1080,
      height: 1920,
    ),
    MediaAssetModel(
      id: 'asset-2',
      filePath: '/media/two.mp4',
      fileName: 'two.mp4',
      mediaType: MediaType.video,
      durationMs: 5000,
      width: 1080,
      height: 1920,
    ),
  ];

  @override
  Future<TemplateProjectInstantiation> instantiateTemplateProject({
    required String templateId,
    required Map<String, String> assignments,
  }) async {
    instantiateTemplateId = templateId;
    instantiateAssignments = Map<String, String>.from(assignments);
    if (failInstantiate) {
      throw StateError(
        "Could not import media for slot 'slot-social-intro-video-1'",
      );
    }
    return TemplateProjectInstantiation(
      projectInfo: const ProjectInfo(
        id: 'template-project-1',
        name: 'Social Intro Project',
        width: 1080,
        height: 1920,
        fps: 30,
        durationMs: 13000,
        trackCount: 2,
        mediaCount: 2,
      ),
      assets: returnNoAssets ? const [] : _assets,
    );
  }

  @override
  Future<void> addMediaAsset(String projectId, MediaAssetModel asset) async {
    (assetsByProject[projectId] ??= []).add(asset);
  }

  @override
  Future<void> saveProjectToEngine(ProjectModel project) async {
    savedProjects[project.id] = project.copyWith(
      eppFilePath: '/docs/projects/${project.id}.epp',
    );
  }

  @override
  Future<ProjectModel?> getProject(String id) async {
    final saved = savedProjects[id];
    if (saved == null) return null;
    return saved.copyWith(mediaAssets: assetsByProject[id] ?? const []);
  }

  @override
  Future<void> deleteProject(String projectId) async {
    deleted.add(projectId);
    savedProjects.remove(projectId);
    assetsByProject.remove(projectId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
