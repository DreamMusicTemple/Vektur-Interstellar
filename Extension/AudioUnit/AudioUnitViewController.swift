import CoreAudioKit
import SwiftUI
import UIKit

/// Principal class of the AUv3 extension: creates the audio unit (AUAudioUnitFactory) and hosts the SwiftUI panel.
public class AudioUnitViewController: AUViewController, AUAudioUnitFactory {
    private var audioUnit: InterstellarAudioUnit?
    private var hosting: UIHostingController<InterstellarPanel>?
    private var panelModel: PanelModel?

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        preferredContentSize = CGSize(width: 860, height: 560)
        if audioUnit != nil { installPanel() }
    }

    /// Called by the host (often off the main thread).
    nonisolated public func createAudioUnit(with componentDescription: AudioComponentDescription) throws -> AUAudioUnit {
        let make: () throws -> InterstellarAudioUnit = {
            try MainActor.assumeIsolated { () throws -> InterstellarAudioUnit in
                let au = try InterstellarAudioUnit(componentDescription: componentDescription, options: [])
                self.audioUnit = au
                if self.isViewLoaded { self.installPanel() }
                return au
            }
        }
        if Thread.isMainThread { return try make() }
        return try DispatchQueue.main.sync(execute: make)
    }

    public override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        panelModel?.setVisible(true)
    }

    public override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        panelModel?.setVisible(false)          // stop timers and animations while the window is closed
    }

    private func installPanel() {
        guard let au = audioUnit, hosting == nil else { return }
        let model = PanelModel(audioUnit: au, canOpenLinks: false)
        let host = UIHostingController(rootView: InterstellarPanel(model: model))
        host.view.backgroundColor = .black
        host.safeAreaRegions = []
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        hosting = host
        panelModel = model
    }
}
