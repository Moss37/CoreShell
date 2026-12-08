#!/usr/bin/env bash
set -euo pipefail

# CoreShell C 端功能模块一键脚手架
# 用法：./Scaffolding/create-feature.sh <FeatureName> [TargetDir]

FEATURE="${1:-}"
TARGET_DIR="${2:-./Sources/Features}"

if [[ -z "$FEATURE" ]]; then
  echo "Usage: $0 <FeatureName> [TargetDir]" >&2
  exit 1
fi

OUT="$TARGET_DIR/$FEATURE"
mkdir -p "$OUT"

cat > "$OUT/${FEATURE}ViewController.swift" <<EOF
import CoreShell
import CoreShellConsumerKit
import UIKit

public struct ${FEATURE}State: Equatable, Sendable {
    public var title: String = "${FEATURE}"
    public var isLoading: Bool = false
}

public enum ${FEATURE}Action: Sendable {
    case setLoading(Bool)
    case updateTitle(String)
}

@MainActor
public final class ${FEATURE}ViewController: UIViewController {
    private let store = ShellStore<${FEATURE}State, ${FEATURE}Action>(
        initialState: ${FEATURE}State()
    ) { state, action in
        switch action {
        case let .setLoading(loading): state.isLoading = loading
        case let .updateTitle(title): state.title = title
        }
    }

    private let titleLabel = ShellLabel(style: .title1, color: .textPrimary)

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = ShellColor.bgCanvas.uiColor
        view.addSubview(titleLabel)
        titleLabel.shell.centerInSuperview()

        store.select(\.title) { [weak self] text in
            self?.titleLabel.text = text
        }
    }
}
EOF

echo "Generated feature module at $OUT/${FEATURE}ViewController.swift"
