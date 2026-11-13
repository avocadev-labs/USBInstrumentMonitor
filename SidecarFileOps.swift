import Foundation

/// The `/fs/*` calls the FILES window makes, on the paired link. Every callback arrives on the main queue.
/// Each transfer is registered with `SidecarTransfers`, so Storage names it and refuses to eject its drive.
struct SidecarFileOps {
    let link: SidecarLink

    private func query(_ path: String, _ fields: [String: String]) -> String {
        var components = URLComponents()
        components.queryItems = fields.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return path + "?" + (components.percentEncodedQuery ?? "")
    }

    /// GET /fs/ls; a not-paired or error line comes back as a failure with its text.
    func list(_ folder: String, completion: @escaping (Result<SidecarListing, SidecarFileError>) -> Void) {
        link.getData(query("/fs/ls", ["path": folder])) { result in
            switch result {
            case .success(let data): completion(SidecarFiles.listing(data))
            case .failure: completion(.failure(.noAnswer))
            }
        }
    }

    /// POST /fs/del | mv | mkdir with parameters in the query and no body; the text reply is "<code> <message>".
    func change(_ action: String, _ fields: [String: String], completion: @escaping (Result<String, Error>) -> Void) {
        link.postData(query("/fs/\(action)", fields), body: Data(), contentType: nil) { result in
            completion(result.map { String(decoding: $0, as: UTF8.self) })
        }
    }

    /// Deletes `paths` one after another (Sidecar has no batch delete), so one refusal does not stop the rest.
    func delete(_ paths: [String], progress: @escaping (Int) -> Void, completion: @escaping (SidecarFiles.DeleteResult) -> Void) {
        var result = SidecarFiles.DeleteResult()
        func next(_ index: Int) {
            guard index < paths.count else { return completion(result) }
            progress(index)
            change("del", ["path": paths[index]]) { reply in
                SidecarFiles.record(&result, path: paths[index], reply: reply)
                next(index + 1)
            }
        }
        next(0)
    }

    /// Downloads one card file in 64 KB pieces (the daemon's practical maximum) to `destination`.
    func download(_ path: String, size: Int, to destination: URL, progress: @escaping (Double) -> Void,
                  completion: @escaping (String?) -> Void) {
        let transfer = SidecarTransfer(direction: .download, volume: SidecarStorage.volume(ofPath: path), path: path)
        guard SidecarTransfers.shared.begin(transfer) else { return completion("that drive is being ejected") }
        var data = Data()
        func piece() {
            guard data.count < size else {
                SidecarTransfers.shared.end(transfer)
                do { try data.write(to: destination, options: .atomic); completion(nil) } catch { completion(error.localizedDescription) }
                return
            }
            progress(size == 0 ? 1 : Double(data.count) / Double(size))
            let length = min(SidecarDefaults.downloadPieceBytes, size - data.count)
            link.getData(query("/fs/get", ["path": path, "off": "\(data.count)", "len": "\(length)"])) { result in
                guard case .success(let chunk) = result, !chunk.isEmpty, chunk.count <= length else {
                    SidecarTransfers.shared.end(transfer)
                    return completion((try? result.get()).map { SidecarFiles.codeLine(String(decoding: $0, as: UTF8.self)).message } ?? "Sidecar did not answer")
                }
                data.append(chunk)
                piece()
            }
        }
        piece()
    }

    /// Uploads a plan: folders first (mkdir -p), then each file in 48 KB chunks with the whole-file CRC-32.
    /// `completion` gets the remote paths that failed, with reasons.
    func upload(_ plan: SidecarFiles.UploadPlan, progress: @escaping (Int, String, Double) -> Void,
                completion: @escaping ([(String, String)]) -> Void) {
        var failed: [(String, String)] = []
        func makeFolders(_ index: Int) {
            guard index < plan.folders.count else { return sendFile(0) }
            change("mkdir", ["path": plan.folders[index], "p": "1"]) { _ in makeFolders(index + 1) }
        }
        func sendFile(_ index: Int) {
            guard index < plan.files.count else { return completion(failed) }
            let item = plan.files[index]
            let transfer = SidecarTransfer(direction: .upload, volume: "SD", path: item.remote)
            guard SidecarTransfers.shared.begin(transfer), let data = try? Data(contentsOf: item.local) else {
                failed.append((item.remote, "cannot read the file"))
                return sendFile(index + 1)
            }
            let crc = SidecarUploadProtocol.crc32(data)
            func chunk(_ offset: Int, resumes: Int) {
                progress(index, item.remote, data.isEmpty ? 1 : Double(offset) / Double(data.count))
                let part = data.subdata(in: offset..<min(data.count, offset + SidecarDefaults.uploadChunkBytes))
                let (body, type) = SidecarUploadProtocol.multipart(part, filename: item.local.lastPathComponent, boundary: UUID().uuidString)
                link.postData(SidecarUploadProtocol.putQuery(remote: item.remote, offset: offset, total: data.count, crc: crc),
                              body: body, contentType: type) { result in
                    let reply = (try? result.get()).map { SidecarUploadProtocol.parse(String(decoding: $0, as: UTF8.self)) } ?? .failed("Sidecar did not answer")
                    switch reply {
                    case .next(let at) where at != offset || resumes < SidecarDefaults.uploadMaxResumes:
                        chunk(at, resumes: at > offset ? resumes : resumes + 1)
                    case .done:
                        SidecarTransfers.shared.end(transfer)
                        sendFile(index + 1)
                    case .next:
                        fail("the Pi did not move on")
                    case .failed(let why):
                        fail(why)
                    }
                }
            }
            func fail(_ why: String) {
                SidecarTransfers.shared.end(transfer)
                failed.append((item.remote, why))
                // The Pi writes "<path>.part" until the last chunk; drop it, except on a full card or a refusal.
                if !why.hasPrefix("403"), !why.hasPrefix("507") { change("del", ["path": item.remote + ".part"]) { _ in } }
                sendFile(index + 1)
            }
            chunk(0, resumes: 0)
        }
        makeFolders(0)
    }

    /// Adds a card file to the POOL; the outcome (SET, BANK FULL…) is only in Sidecar's log.
    func poolAdd(_ line: String, completion: @escaping (Bool) -> Void) {
        link.postData("/cmd", body: SidecarUploadProtocol.commandBody(line), contentType: "application/x-www-form-urlencoded") {
            completion((try? $0.get()) != nil)
        }
    }
}
