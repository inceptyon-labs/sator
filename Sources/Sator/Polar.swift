import Foundation

/// Polar sells the licenses and checks them. Nothing here is secret: apps make these calls
/// without a token.
struct Polar: LicenseServer {
    static let organizationID = "06a0b65b-785b-4970-bef8-8ebf6274f719"
    /// Sator's license benefit. A key works across the organization, so this tells one for
    /// Sator from one for another of its apps.
    static let benefitID = "7f6e7a19-74c8-4e07-be3e-bc40c6e991a4"
    static let checkout = URL(string: "https://buy.polar.sh/polar_cl_E9LMqjqCbHuDIkyEmpPImoKQA0iIYqQZmHsXZ0DC4X4")!
    /// Where buyers find their key, and free one of its Macs.
    static let portal = URL(string: "https://polar.sh/inceptyon-labs-llc/portal")!
    static let price = "$14.99"

    func activate(key: String, macName: String) async throws -> LicenseActivation {
        let data = try await post("activate", ["key": key, "label": macName])
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let answer = try decoder.decode(Activated.self, from: data)
        guard answer.licenseKey.benefitId == Self.benefitID else {
            // The other app's key gave up one of its Macs for this.
            try? await deactivate(key: key, activationID: answer.id)
            throw LicenseError.otherApp
        }
        return LicenseActivation(id: answer.id, email: answer.licenseKey.customer?.email)
    }

    func validate(key: String, activationID: String) async throws {
        _ = try await post("validate", ["key": key, "activation_id": activationID, "benefit_id": Self.benefitID])
    }

    func deactivate(key: String, activationID: String) async throws {
        _ = try await post("deactivate", ["key": key, "activation_id": activationID])
    }

    /// Names no API version: Polar removes each one after about nine months, and copies of
    /// Sator that still named it couldn't activate anymore.
    private func post(_ action: String, _ body: [String: String]) async throws -> Data {
        var request = URLRequest(url: URL(string: "https://api.polar.sh/v1/customer-portal/license-keys/\(action)")!,
                                 timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body.merging(["organization_id": Self.organizationID]) { $1 })
        let data: Data, response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw LicenseError.unreachable
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw Self.failure(status, data) }
        return data
    }

    /// Polar also answers 404 for an address or API version it dropped, with no `error` in the
    /// body. That says nothing about the key, so it mustn't end a license.
    static func failure(_ status: Int, _ body: Data) -> LicenseError {
        let error = (try? JSONDecoder().decode(Failure.self, from: body))?.error
        return switch (status, error) {
        case (404, "ResourceNotFound"): .notFound
        case (403, "NotPermitted"): .notPermitted
        default: .server(status)
        }
    }

    private struct Activated: Decodable {
        struct Key: Decodable {
            struct Customer: Decodable { let email: String? }
            let benefitId: String
            let customer: Customer?
        }
        let id: String
        let licenseKey: Key
    }

    private struct Failure: Decodable { let error: String? }
}
