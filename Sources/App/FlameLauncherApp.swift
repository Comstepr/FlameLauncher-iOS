import SwiftUI
import UIKit

// 진입점은 `Sources/Natives/main.m` + `FlameAppDelegate` 다.
// SwiftUI 의 `@main` 을 쓰지 않는 이유는 main.m 머리말 참고
// (JLI 가 프로세스 진입점을 다시 호출한다).

/// 안드로이드는 화면마다 Activity 였지만(MainActivity / SettingsActivity / ...),
/// iOS 는 NavigationStack 하나로 충분하다 — Intent·결과 콜백·백스택 관리가 통째로 사라진다.
struct RootView: View {
    @Environment(LauncherModel.self) private var launcher

    var body: some View {
        @Bindable var launcher = launcher

        NavigationStack(path: $launcher.path) {
            MainView()
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .settings:
                        SettingsView()
                    case .instanceSettings(let id):
                        InstanceSettingsView(instanceId: id)
                    case .contentBrowser:
                        ContentBrowserView()
                    case .terracotta:
                        TerracottaView()
                    case .contentDetail(let item):
                        ContentDetailView(item: item)
                    case .keyLayout:
                        KeyLayoutEditorView()
                    case .crashReport(let id):
                        CrashReportView(instanceId: id)
                    }
                }
        }
        .background {
            GamePresentation(instance: launcher.runningInstance, launcher: launcher)
        }
        // JIT 은 실행 시점이 아니라 **여기서** 미리 확보한다. 설치가 끝나자마자 실행으로
        // 이어지는 흐름(installAndPlay) 한가운데서 StikDebug 로 튀어나가지 않게 하려는 것이다.
        .task {
            // 페어링 파일부터 챙긴다 — 밖에서 들어온 걸 거두고, 없으면 키체인에서 되살린다.
            // (JIT 경로가 그 파일을 쓰므로 JIT 준비보다 **먼저**여야 한다)
            PairingFile.restoreIfNeeded()
            await JITStatus.shared.prepareAtLaunch()
            // JIT 을 확보한 **다음에** 이어서 실행한다. 순서가 바뀌면 게임 화면이
            // JIT 게이트에 걸려 멈춰 선다(부팅 중 코드 캐시를 못 잡아 죽기 때문).
            launcher.resumePendingLaunchIfNeeded()
        }
    }
}

/// Use our own full-screen hosting controller so UIKit consults the active
/// game window for pointer lock, even after we move the SDL view out of its window.
private struct GamePresentation: UIViewControllerRepresentable {
    let instance: InstanceMeta?
    let launcher: LauncherModel

    func makeUIViewController(context: Context) -> Presenter {
        Presenter()
    }

    func updateUIViewController(_ controller: Presenter, context: Context) {
        controller.instance = instance
        controller.launcher = launcher
        Task { @MainActor in
            controller.updatePresentation()
        }
    }

    final class Presenter: UIViewController {
        var instance: InstanceMeta?
        weak var launcher: LauncherModel?
        private weak var game: GameHostingController?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            updatePresentation()
        }

        func updatePresentation() {
            guard let instance, let launcher else {
                game?.presentingViewController?.dismiss(animated: true)
                return
            }
            guard game == nil, viewIfLoaded?.window != nil else { return }

            let controller = GameHostingController(instance: instance, launcher: launcher)
            controller.modalPresentationStyle = .fullScreen
            game = controller
            present(controller, animated: true)
        }
    }
}

@MainActor
enum GamePointerLock {
    static private(set) var isRequested = false

    static func setRequested(_ locked: Bool, for game: UIViewController) {
        guard isRequested != locked else { return }
        isRequested = locked
        game.setNeedsUpdateOfPrefersPointerLocked()
        game.viewIfLoaded?.window?.rootViewController?.setNeedsUpdateOfPrefersPointerLocked()
        print("[FlameLauncher] Pointer lock requested: \(locked)")
    }
}

private final class GameHostingController: UIHostingController<AnyView> {
    override var prefersPointerLocked: Bool { GamePointerLock.isRequested }
    override var childViewControllerForPointerLock: UIViewController? { nil }

    init(instance: InstanceMeta, launcher: LauncherModel) {
        super.init(rootView: AnyView(EmptyView()))
        rootView = AnyView(
            GameView(meta: instance, onPointerLockChange: { [weak self] locked in
                guard let self else { return }
                GamePointerLock.setRequested(locked, for: self)
            })
            .environment(launcher)
            .environment(AuthStore.shared)
            .preferredColorScheme(.dark)
            .tint(FlameColor.primary)
        )
    }

    @MainActor required dynamic init?(coder: NSCoder) {
        fatalError("GameHostingController must be created with an instance")
    }
}

enum Route: Hashable {
    case settings
    case instanceSettings(String)
    case contentBrowser
    case contentDetail(ContentItem)
    case keyLayout
    case terracotta
    case crashReport(String)
}
