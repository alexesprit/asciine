import AppKit
import ScreenSaver

final class DevelopmentMaterialsSection: NSObject, DevelopmentDiagnosticSection {
    private static let applySelector = NSSelectorFromString("applyDevelopmentMaterials:")
    private static let diagnosticsSelector = NSSelectorFromString("developmentMaterialDiagnostics")

    private let surface = NSPopUpButton()
    private let model = NSPopUpButton()
    private let details = NSTextField(wrappingLabelWithString: "")
    private let status = NSTextField(wrappingLabelWithString: "")
    private let controls = NSStackView()
    private let reset = NSButton(title: "Reset Selected", target: nil, action: nil)
    private let resetAll = NSButton(title: "Reset All", target: nil, action: nil)
    private let names = ["Pigment R", "Pigment G", "Pigment B", "Mirror p", "Roughness", "F0 R", "F0 G", "F0 B"]
    private let models = ["authored", "diffuse", "mirror", "ggx", "diffuse-ggx"]
    private var sliders: [NSSlider] = []
    private var readouts: [NSTextField] = []
    private var rows: [NSStackView] = []
    private var surfaceIDs: [String] = []
    private weak var saverView: ScreenSaverView?
    let containerView = NSStackView()

    init(saverView: ScreenSaverView) {
        self.saverView = saverView
        super.init()
        configureDiagnosticStack(containerView)
        controls.orientation = .vertical
        controls.alignment = .leading
        controls.spacing = 6
        surface.controlSize = .small
        surface.target = self
        surface.action = #selector(selectSurface)
        surface.setAccessibilityLabel("Editable surface")
        model.autoenablesItems = false
        (model.cell as? NSPopUpButtonCell)?.altersStateOfSelectedItem = false
        model.addItems(withTitles: [
            "Authored Default", "Diffuse", "Legacy Mirror/Diffuse", "Isotropic GGX", "Diffuse + GGX",
        ])
        model.controlSize = .small
        model.target = self
        model.action = #selector(updateMaterial)
        model.setAccessibilityLabel("Reflection model")
        controls.addArrangedSubview(labeledRow("Surface", surface))
        controls.addArrangedSubview(labeledRow("Material", model))
        for title in names {
            let slider = NSSlider(value: 0, minValue: 0, maxValue: 1, target: self, action: #selector(updateMaterial))
            slider.controlSize = .small
            slider.isContinuous = true
            slider.setAccessibilityLabel(title)
            let readout = NSTextField(labelWithString: "")
            let row = sliderRow(title, slider, readout)
            sliders.append(slider)
            readouts.append(readout)
            rows.append(row)
            controls.addArrangedSubview(row)
        }
        reset.target = self
        reset.action = #selector(resetSelected)
        resetAll.target = self
        resetAll.action = #selector(resetMaterials)
        for button in [reset, resetAll] { button.controlSize = .small }
        controls.addArrangedSubview(NSStackView(views: [reset, resetAll]))
        for label in [details, status] {
            label.font = .systemFont(ofSize: 10)
            label.textColor = .secondaryLabelColor
            label.widthAnchor.constraint(equalToConstant: 260).isActive = true
        }
        controls.addArrangedSubview(details)
        containerView.addArrangedSubview(sectionHeading("MATERIALS"))
        containerView.addArrangedSubview(status)
        containerView.addArrangedSubview(controls)
        refresh()
    }

    func refresh() {
        let diagnostics: [String: Any]? = diagnosticValue(from: saverView, selector: Self.diagnosticsSelector)
        let surfaces = diagnostics?["surfaces"] as? [[String: Any]] ?? []
        status.stringValue = diagnostics?["summary"] as? String ?? "Material editing is unavailable."
        controls.isHidden = surfaces.isEmpty
        let ids = surfaces.compactMap { $0["id"] as? String }
        if ids != surfaceIDs {
            surfaceIDs = ids
            surface.removeAllItems()
            surface.addItems(withTitles: surfaces.compactMap { $0["name"] as? String })
        }
        let index = surface.indexOfSelectedItem
        guard surfaces.indices.contains(index) else { return }
        let material = surfaces[index]
        let mode = material["mode"] as? String ?? "authored"
        let active = diagnostics?["active"] as? Bool == true
        model.isEnabled = active
        let selectedModel = models.firstIndex(of: mode) ?? 0
        if model.indexOfSelectedItem != selectedModel { model.selectItem(at: selectedModel) }
        for (index, item) in model.itemArray.enumerated() {
            let mark: NSControl.StateValue = index == selectedModel ? .on : .off
            if item.state != mark { item.state = mark }
        }
        let pigment = (material["pigment"] as? [NSNumber])?.map(\.doubleValue) ?? [0, 0, 0]
        let f0 = (material["f0"] as? [NSNumber])?.map(\.doubleValue) ?? [0.04, 0.04, 0.04]
        let values =
            pigment + [
                (material["probability"] as? NSNumber)?.doubleValue ?? 0.48,
                (material["roughness"] as? NSNumber)?.doubleValue ?? 0.35,
            ] + f0
        let showsGGX = mode == "ggx" || mode == "diffuse-ggx"
        for (index, value) in values.enumerated() {
            if sliders[index].doubleValue != value { sliders[index].doubleValue = value }
            sliders[index].isEnabled = active && mode != "authored"
            readouts[index].stringValue = String(format: "%.3f", value)
            rows[index].isHidden =
                index < 3 ? mode == "ggx" : index == 3 ? mode == "diffuse" || showsGGX : !showsGGX
        }
        details.stringValue =
            switch mode {
            case "ggx":
                "Linear RGB F0. Pigment supplies the glyph illumination reference. Narrow lobes have limited precision at grazing angles."
            case "diffuse-ggx":
                "Linear RGB pigment controls diffuse reflection. Roughness and linear RGB F0 control the GGX lobe."
            case "mirror", "authored":
                "Linear RGB pigment. Mirror probability selects ideal reflection or diffuse scattering."
            default: "Pigment is linear RGB."
            }
        reset.isEnabled = mode != "authored"
        resetAll.isEnabled = surfaces.contains { $0["mode"] as? String != "authored" }
    }

    @objc private func selectSurface() { refresh() }

    @objc private func updateMaterial() {
        guard surfaceIDs.indices.contains(surface.indexOfSelectedItem),
            models.indices.contains(model.indexOfSelectedItem)
        else { return }
        let values = sliders.map(\.doubleValue)
        submit([
            "surface": surfaceIDs[surface.indexOfSelectedItem], "mode": models[model.indexOfSelectedItem],
            "pigment": Array(values[0..<3]), "probability": values[3], "roughness": values[4],
            "f0": Array(values[5...]),
        ])
    }

    @objc private func resetSelected() {
        guard surfaceIDs.indices.contains(surface.indexOfSelectedItem) else { return }
        submit(["surface": surfaceIDs[surface.indexOfSelectedItem], "mode": "authored"])
    }

    @objc private func resetMaterials() { submit(["action": "resetAll"]) }

    private func submit(_ fields: [String: Any]) {
        applyDiagnosticPayload(fields as NSDictionary, to: saverView, selector: Self.applySelector)
        refresh()
    }
}
