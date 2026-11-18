import UIKit

final class SettingsViewController: UIViewController {

    var onSaved: (() -> Void)?

    private let urlField: UITextField = {
        let field = UITextField()
        field.placeholder = "例如 192.168.1.10:8080 或 http://…"
        field.borderStyle = .roundedRect
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.keyboardType = .URL
        field.clearButtonMode = .whileEditing
        field.backgroundColor = UIColor(white: 0.18, alpha: 1)
        field.textColor = .white
        field.keyboardAppearance = .dark
        return field
    }()

    private let secretField: UITextField = {
        let field = UITextField()
        field.placeholder = "留空表示不使用认证（可选）"
        field.borderStyle = .roundedRect
        field.autocorrectionType = .no
        field.autocapitalizationType = .none
        field.clearButtonMode = .whileEditing
        field.backgroundColor = UIColor(white: 0.18, alpha: 1)
        field.textColor = .white
        field.keyboardAppearance = .dark
        return field
    }()

    private let hintLabel: UILabel = {
        let label = UILabel()
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: 13)
        label.textColor = .lightGray
        label.text = "填 ImmichFrame 服务端地址（手机浏览器能打开相框页面的那个地址）。保存后立即开始加载。\n\n想再进本页面：在相框画面上下拉，或双指长按 1 秒。\n本机相册不会被读取，照片全部来自你自己的 Immich 服务器。"
        return label
    }()

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "相框设置"
        view.backgroundColor = .black

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "保存",
            style: .done,
            target: self,
            action: #selector(saveTapped)
        )

        urlField.text = Settings.serverURL
        secretField.text = Settings.authSecret

        let stack = UIStackView(arrangedSubviews: [
            makeLabel("服务器地址"),
            urlField,
            makeLabel("认证密钥 authSecret"),
            secretField,
            hintLabel,
        ])
        stack.axis = .vertical
        stack.spacing = 12
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
        ])
    }

    private func makeLabel(_ text: String) -> UILabel {
        let label = UILabel()
        label.text = text
        label.textColor = .white
        label.font = .boldSystemFont(ofSize: 15)
        return label
    }

    @objc private func saveTapped() {
        let url = (urlField.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            let alert = UIAlertController(title: "地址不能为空", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "好", style: .default))
            present(alert, animated: true)
            return
        }
        Settings.save(url: url, secret: secretField.text ?? "")
        dismiss(animated: true) { [weak self] in
            self?.onSaved?()
        }
    }
}
