import CMPV

/// Swift value of an mpv_node, so property values can cross threads.
public enum MPVNode: Sendable, Equatable {
    case none
    case string(String)
    case flag(Bool)
    case int(Int64)
    case double(Double)
    case array([MPVNode])
    case map([String: MPVNode])

    public var string: String? {
        if case .string(let s) = self { return s }
        return nil
    }

    public var bool: Bool? {
        if case .flag(let b) = self { return b }
        return nil
    }

    public var int: Int64? {
        switch self {
        case .int(let i): return i
        case .double(let d): return Int64(d)
        default: return nil
        }
    }

    public var double: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        default: return nil
        }
    }

    public var array: [MPVNode]? {
        if case .array(let a) = self { return a }
        return nil
    }

    public var map: [String: MPVNode]? {
        if case .map(let m) = self { return m }
        return nil
    }

    public subscript(key: String) -> MPVNode? { map?[key] }

    init(_ node: mpv_node) {
        switch node.format {
        case MPV_FORMAT_STRING:
            self = .string(node.u.string.map { String(cString: $0) } ?? "")
        case MPV_FORMAT_FLAG:
            self = .flag(node.u.flag != 0)
        case MPV_FORMAT_INT64:
            self = .int(node.u.int64)
        case MPV_FORMAT_DOUBLE:
            self = .double(node.u.double_)
        case MPV_FORMAT_NODE_ARRAY:
            guard let list = node.u.list?.pointee else { self = .array([]); return }
            self = .array((0..<Int(list.num)).map { MPVNode(list.values[$0]) })
        case MPV_FORMAT_NODE_MAP:
            guard let list = node.u.list?.pointee else { self = .map([:]); return }
            var out: [String: MPVNode] = [:]
            for i in 0..<Int(list.num) {
                out[String(cString: list.keys[i]!)] = MPVNode(list.values[i])
            }
            self = .map(out)
        default:
            self = .none
        }
    }
}
