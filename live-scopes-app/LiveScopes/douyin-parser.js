// douyin-parser.js — 抖音原画地址解析核心
// 来源：从「抖音原画地址」v0.1.3 插件 popup.js 抽取的纯解析模块
// （已去掉 Chrome API、DOM、弹窗 UI 相关代码；解析逻辑与插件完全一致）
// 输入输出见文件末尾的 extractDouyinOrigin(input)。
// 运行环境：JavaScriptCore（iOS 16.4+）或 Node.js。
// 注意：依赖全局 TextEncoder / TextDecoder（JSC 与 Node 均提供）。

// ---- src/domain/limits.ts ----
var DEFAULT_LIMITS = {
	maxTotalBytes: 4194304,
	maxChunks: 4096,
	maxRecordBytes: 2097152,
	maxRecords: 1e4,
	maxDepth: 64,
	maxNodes: 1e5,
	maxRefDepth: 8,
	maxUrlChars: 16384,
	maxJsonStringDepth: 3
};

// ---- src/domain/errors.ts ----
var RETRYABLE = /* @__PURE__ */ new Set([
	"PAGE_LOADING",
	"DATA_INCOMPLETE",
	"READ_TIMEOUT"
]);
var ERROR_MESSAGES = {
	UNSUPPORTED_PAGE: "请先打开抖音直播间网页，再点击插件。",
	ACCESS_DENIED: "无法读取当前页面，请重新点击插件；受管理浏览器可能禁止插件访问。",
	PAGE_LOADING: "页面还在加载，请稍后重新解析。",
	PAGE_CHANGED: "直播间已切换，请重新解析。",
	ROOM_MISMATCH: "页面数据与当前直播间不一致，请刷新直播间后重试。",
	ROOM_OFFLINE: "当前页面显示直播已结束，开播后再试。",
	ROOM_STATE_UNKNOWN: "无法确认当前房间直播状态，请刷新后重试。",
	SCHEMA_UNSUPPORTED: "暂不支持当前页面的数据结构，请更新插件或提供脱敏诊断。",
	DATA_INCOMPLETE: "页面数据不完整，请刷新后重新解析。",
	DATA_LIMIT_EXCEEDED: "页面数据超过处理限制，暂时无法解析。",
	ORIGIN_UNAVAILABLE: "当前页面未提供可确认的原画地址。",
	HLS_UNAVAILABLE: "已发现原画信息，但没有本版支持的 HLS 地址。",
	UNSUPPORTED_STREAM: "当前是本版不支持的编码、加密或特殊直播流。",
	AMBIGUOUS_ROOM: "页面出现多个冲突的当前房间记录，请刷新后重试。",
	UNSUPPORTED_CDN: "当前流域名尚未支持，请更新插件。",
	INVALID_MEDIA_URL: "流地址格式不完整或不受支持，不能复制。",
	READ_TIMEOUT: "读取超时，请重新解析。",
	COPY_FAILED: "自动复制失败，请在地址框中手动复制。",
	INTERNAL_ERROR: "解析出现异常，请重试；诊断中保留错误代码。"
};
function failure(code, message) {
	return {
		ok: false,
		code,
		retryable: RETRYABLE.has(code),
		message: message ?? ERROR_MESSAGES[code]
	};
}
function isFailure(value) {
	if (!value || typeof value !== "object") return false;
	const record = value;
	return record.ok === false && typeof record.code === "string";
}

// ---- src/domain/room-url.ts ----
var ROOM_PATH = /^\/(\d{1,32})\/?$/;
function parseRoomUrl(raw) {
	if (typeof raw !== "string" || raw.length === 0 || raw.length > 4096) return failure("UNSUPPORTED_PAGE");
	let url;
	try {
		url = new URL(raw);
	} catch {
		return failure("UNSUPPORTED_PAGE");
	}
	if (url.protocol !== "https:" || url.hostname !== "live.douyin.com") return failure("UNSUPPORTED_PAGE");
	const match = ROOM_PATH.exec(url.pathname);
	if (!match?.[1]) return failure("UNSUPPORTED_PAGE");
	const webRid = match[1];
	return {
		ok: true,
		webRid,
		roomUrl: `https://live.douyin.com/${webRid}`
	};
}
function decideCopy(input) {
	if (input.now - input.capturedAt > 3e4) return { action: "refresh" };
	if (!input.confirmed.ok) return input.confirmed;
	if (input.context.documentId && input.confirmed.documentId !== input.context.documentId) return failure("PAGE_CHANGED");
	const location = parseRoomUrl(input.confirmed.href);
	if (!location.ok || location.webRid !== input.context.webRid || location.roomUrl !== input.context.roomUrl) return failure("PAGE_CHANGED");
	return { action: "copy" };
}

// ---- src/domain/origin-policy.ts ----
var CODEC_RANK = {
	h265: 0,
	h264: 1,
	unknown: 9
};
var BRANCH_RANK = {
	web_stream_url: 0,
	"room.stream_url": 1
};
function normalizeCodec(value) {
	if (typeof value !== "string") return "unknown";
	const normalized = value.trim().toLowerCase();
	if (normalized === "h265" || normalized === "hevc" || normalized === "265" || normalized === "bytevc1") return "h265";
	if (normalized === "h264" || normalized === "avc" || normalized === "264") return "h264";
	return "unknown";
}
function selectOrigin(candidates) {
	if (candidates.length === 0) return failure("ORIGIN_UNAVAILABLE");
	const sorted = [...candidates].sort((left, right) => {
		const byCodec = CODEC_RANK[left.codec] - CODEC_RANK[right.codec];
		if (byCodec !== 0) return byCodec;
		const byBranch = BRANCH_RANK[left.branch] - BRANCH_RANK[right.branch];
		if (byBranch !== 0) return byBranch;
		if (left.evidence.fieldPath < right.evidence.fieldPath) return -1;
		if (left.evidence.fieldPath > right.evidence.fieldPath) return 1;
		return 0;
	});
	const seen = /* @__PURE__ */ new Set();
	const deduped = [];
	for (const candidate of sorted) {
		if (seen.has(candidate.url)) continue;
		seen.add(candidate.url);
		deduped.push(candidate);
	}
	const stable = deduped.map((candidate, index) => ({
		...candidate,
		id: `origin-${index + 1}`
	}));
	const selected = stable[0];
	if (!selected) return failure("ORIGIN_UNAVAILABLE");
	return {
		ok: true,
		selectedId: selected.id,
		candidates: stable
	};
}

// ---- src/domain/media-url.ts ----
var CDN_HOSTS = ["douyincdn.com", "douyinliving.com"];
function hasControlOrSpace(raw) {
	for (let index = 0; index < raw.length; index += 1) {
		const code = raw.charCodeAt(index);
		if (code <= 32 || code === 127) return true;
	}
	return /\s/u.test(raw);
}
function isAudioOnlyUrl(raw) {
	const hash = raw.indexOf("#");
	const withoutHash = hash === -1 ? raw : raw.slice(0, hash);
	const queryAt = withoutHash.indexOf("?");
	if (queryAt === -1) return false;
	const query = withoutHash.slice(queryAt + 1);
	let enabled = false;
	for (const part of query.split("&")) {
		if (!part) continue;
		const eq = part.indexOf("=");
		const keyRaw = eq === -1 ? part : part.slice(0, eq);
		const valueRaw = eq === -1 ? "" : part.slice(eq + 1);
		let key;
		let value;
		try {
			key = decodeURIComponent(keyRaw.replaceAll("+", "%2B"));
			value = decodeURIComponent(valueRaw.replaceAll("+", "%2B"));
		} catch {
			return true;
		}
		if (key.toLowerCase() !== "only_audio") continue;
		const normalized = value.toLowerCase();
		if (normalized === "1" || normalized === "true" || normalized === "yes") enabled = true;
	}
	return enabled;
}
function validateMediaUrl(raw, limits = DEFAULT_LIMITS) {
	if (typeof raw !== "string" || raw.length === 0 || raw.length > limits.maxUrlChars) return failure("INVALID_MEDIA_URL");
	if (hasControlOrSpace(raw)) return failure("INVALID_MEDIA_URL");
	let url;
	try {
		url = new URL(raw);
	} catch {
		return failure("INVALID_MEDIA_URL");
	}
	if (url.protocol !== "http:" && url.protocol !== "https:") return failure("INVALID_MEDIA_URL");
	if (url.username || url.password || url.hash || raw.includes("#")) return failure("INVALID_MEDIA_URL");
	if (url.port) {
		const expected = url.protocol === "http:" ? "80" : "443";
		if (url.port !== expected) return failure("INVALID_MEDIA_URL");
	}
	const hostname = url.hostname.toLowerCase().replace(/\.$/, "");
	if (!hostname || hostname === "localhost" || hostname.endsWith(".localhost")) return failure("UNSUPPORTED_CDN");
	if (hostname.includes(":") || /^\d{1,3}(\.\d{1,3}){3}$/.test(hostname)) return failure("UNSUPPORTED_CDN");
	if (!CDN_HOSTS.some((base) => hostname === base || hostname.endsWith(`.${base}`))) return failure("UNSUPPORTED_CDN");
	if (!url.pathname.toLowerCase().endsWith(".m3u8")) return failure("INVALID_MEDIA_URL");
	if (isAudioOnlyUrl(raw)) return failure("INVALID_MEDIA_URL");
	return {
		ok: true,
		original: raw
	};
}

// ---- src/parser/json-safe.ts ----
var BLOCKED_KEYS = /* @__PURE__ */ new Set([
	"__proto__",
	"constructor",
	"prototype"
]);
function sanitizeJson(root, limits) {
	const counter = { nodes: 0 };
	const accept = (_value) => {
		counter.nodes += 1;
		return counter.nodes <= limits.maxNodes;
	};
	if (!accept(root)) return failure("DATA_LIMIT_EXCEEDED");
	if (root === null || typeof root !== "object") return root;
	const rootTarget = Array.isArray(root) ? [] : Object.create(null);
	const stack = [{
		source: root,
		target: rootTarget,
		depth: 1,
		keys: ownKeys(root),
		index: 0
	}];
	while (stack.length > 0) {
		const frame = stack[stack.length - 1];
		if (!frame) break;
		if (frame.index >= frame.keys.length) {
			stack.pop();
			continue;
		}
		const key = frame.keys[frame.index];
		frame.index += 1;
		if (key === void 0 || BLOCKED_KEYS.has(key)) continue;
		const value = frame.source[key];
		if (value !== null && typeof value === "object") {
			if (frame.depth >= limits.maxDepth) return failure("DATA_LIMIT_EXCEEDED");
			if (!accept(value)) return failure("DATA_LIMIT_EXCEEDED");
			const child = Array.isArray(value) ? [] : Object.create(null);
			assign(frame.target, key, child);
			stack.push({
				source: value,
				target: child,
				depth: frame.depth + 1,
				keys: ownKeys(value),
				index: 0
			});
			continue;
		}
		if (!accept(value)) return failure("DATA_LIMIT_EXCEEDED");
		assign(frame.target, key, value);
	}
	return rootTarget;
}
function parseJsonValue(raw, limits) {
	if (byteLength(raw) > limits.maxRecordBytes) return failure("DATA_LIMIT_EXCEEDED");
	let parsed;
	try {
		parsed = JSON.parse(raw);
	} catch {
		return failure("SCHEMA_UNSUPPORTED");
	}
	const clean = sanitizeJson(parsed, limits);
	if (isFailure(clean)) return clean;
	return clean;
}
function byteLength(value) {
	return new TextEncoder().encode(value).length;
}
function ownKeys(value) {
	return Object.keys(value).filter((key) => !BLOCKED_KEYS.has(key));
}
function assign(target, key, value) {
	if (Array.isArray(target)) {
		target[Number(key)] = value;
		return;
	}
	target[key] = value;
}

// ---- src/parser/flight.ts ----
var decoder = new TextDecoder("utf-8", { fatal: false });
function parseFlight(chunks, limits) {
	if (!Array.isArray(chunks) || chunks.length > limits.maxChunks) return failure("DATA_LIMIT_EXCEEDED");
	let chars = 0;
	for (const chunk of chunks) {
		if (typeof chunk !== "string") return failure("SCHEMA_UNSUPPORTED");
		chars += chunk.length;
		if (chars > limits.maxTotalBytes) return failure("DATA_LIMIT_EXCEEDED");
	}
	const bytes = new TextEncoder().encode(chunks.join(""));
	if (bytes.byteLength > limits.maxTotalBytes) return failure("DATA_LIMIT_EXCEEDED");
	return parseFlightBytes(bytes, limits);
}
function parseFlightBytes(bytes, limits) {
	const records = /* @__PURE__ */ new Map();
	let offset = 0;
	let count = 0;
	while (offset < bytes.length) {
		if (count >= limits.maxRecords) return failure("DATA_LIMIT_EXCEEDED");
		const header = readId$1(bytes, offset);
		if (isFailure(header)) return header;
		offset = header.next;
		if (offset >= bytes.length) return failure("DATA_INCOMPLETE");
		const marker = bytes[offset];
		if (marker === void 0) return failure("DATA_INCOMPLETE");
		if (marker === 84) {
			const text = readTextRecord(bytes, offset + 1, limits);
			if (isFailure(text)) return text;
			const conflict = putRecord(records, header.id, {
				kind: "text",
				id: header.id,
				text: text.text
			});
			if (conflict) return conflict;
			offset = text.next;
		} else if (marker === 73) {
			const line = readLine(bytes, offset + 1);
			if (isFailure(line)) return line;
			const conflict = putRecord(records, header.id, {
				kind: "skipped",
				id: header.id,
				tag: "I",
				raw: line.raw
			});
			if (conflict) return conflict;
			offset = line.next;
		} else if (isJsonStart(marker)) {
			const line = readLine(bytes, offset);
			if (isFailure(line)) return line;
			if (line.raw.length === 0) return failure("SCHEMA_UNSUPPORTED");
			if (line.byteLength > limits.maxRecordBytes) return failure("DATA_LIMIT_EXCEEDED");
			const value = parseJsonValue(line.raw, limits);
			if (isFailure(value)) return value;
			const conflict = putRecord(records, header.id, {
				kind: "json",
				id: header.id,
				raw: line.raw,
				value
			});
			if (conflict) return conflict;
			offset = line.next;
		} else if (isUpperAscii(marker) || isKnownBinaryTag(marker)) return failure("SCHEMA_UNSUPPORTED");
		else return failure("SCHEMA_UNSUPPORTED");
		count += 1;
	}
	return {
		records,
		byteLength: bytes.byteLength
	};
}
function getFlightRecord(table, id) {
	const exact = table.records.get(id);
	if (exact) return exact;
	const wanted = id.toLowerCase();
	for (const [key, record] of table.records) if (key.toLowerCase() === wanted) return record;
}
function putRecord(records, id, record) {
	const previous = records.get(id);
	if (!previous) {
		records.set(id, record);
		return null;
	}
	if (sameRecord(previous, record)) return null;
	return failure("SCHEMA_UNSUPPORTED");
}
function sameRecord(left, right) {
	if (left.kind !== right.kind) return false;
	if (left.kind === "text" && right.kind === "text") return left.text === right.text;
	if (left.kind === "json" && right.kind === "json") return left.raw === right.raw;
	if (left.kind === "skipped" && right.kind === "skipped") return left.tag === right.tag && left.raw === right.raw;
	return false;
}
function readId$1(bytes, offset) {
	let cursor = offset;
	let id = "";
	while (cursor < bytes.length && isHex(bytes[cursor])) {
		id += String.fromCharCode(bytes[cursor] ?? 0);
		cursor += 1;
	}
	if (!id) return failure(cursor >= bytes.length ? "DATA_INCOMPLETE" : "SCHEMA_UNSUPPORTED");
	if (cursor >= bytes.length) return failure("DATA_INCOMPLETE");
	if (bytes[cursor] !== 58) return failure("SCHEMA_UNSUPPORTED");
	return {
		id,
		next: cursor + 1
	};
}
function readLine(bytes, offset) {
	const end = bytes.indexOf(10, offset);
	if (end < 0) return failure("DATA_INCOMPLETE");
	const slice = bytes.subarray(offset, end);
	return {
		raw: decoder.decode(slice),
		byteLength: slice.byteLength,
		next: end + 1
	};
}
function readTextRecord(bytes, offset, limits) {
	let cursor = offset;
	let hex = "";
	while (cursor < bytes.length && isHex(bytes[cursor])) {
		hex += String.fromCharCode(bytes[cursor] ?? 0);
		cursor += 1;
		if (hex.length > 7) return failure("DATA_LIMIT_EXCEEDED");
	}
	if (!hex) return failure(cursor >= bytes.length ? "DATA_INCOMPLETE" : "SCHEMA_UNSUPPORTED");
	if (cursor >= bytes.length || bytes[cursor] !== 44) return failure(cursor >= bytes.length ? "DATA_INCOMPLETE" : "SCHEMA_UNSUPPORTED");
	const length = Number.parseInt(hex, 16);
	if (!Number.isSafeInteger(length) || length < 0) return failure("SCHEMA_UNSUPPORTED");
	if (length > limits.maxRecordBytes) return failure("DATA_LIMIT_EXCEEDED");
	const start = cursor + 1;
	if (start + length > bytes.length) return failure("DATA_INCOMPLETE");
	return {
		text: decoder.decode(bytes.subarray(start, start + length)),
		next: start + length
	};
}
function isHex(byte) {
	if (byte === void 0) return false;
	return byte >= 48 && byte <= 57 || byte >= 65 && byte <= 70 || byte >= 97 && byte <= 102;
}
function isJsonStart(byte) {
	return byte === 34 || byte === 123 || byte === 91 || byte === 45 || byte === 116 || byte === 102 || byte === 110 || byte >= 48 && byte <= 57;
}
function isUpperAscii(byte) {
	return byte >= 65 && byte <= 90;
}
function isKnownBinaryTag(byte) {
	return byte === 65 || byte === 79 || byte === 111 || byte === 98 || byte === 85 || byte === 83 || byte === 115 || byte === 76 || byte === 108 || byte === 71 || byte === 103 || byte === 77 || byte === 109 || byte === 86;
}

// ---- src/parser/douyin-room.ts ----
function findCurrentRoom(table, webRid, limits = DEFAULT_LIMITS) {
	const hits = collectRoomHits(table, limits);
	if (isFailure(hits)) return hits;
	const matched = [];
	for (const hit of hits) {
		const declared = own(hit.roomInfo, "web_rid");
		if (typeof declared !== "string" || declared !== webRid) continue;
		const identified = identify(hit.roomInfo, hit.recordId);
		if (isFailure(identified)) return identified;
		matched.push(identified);
	}
	if (matched.length === 0) return failure(hits.length === 0 ? "SCHEMA_UNSUPPORTED" : "ROOM_MISMATCH");
	const first = matched[0];
	if (!first) return failure("SCHEMA_UNSUPPORTED");
	if (matched.some((hit) => hit.fingerprint !== first.fingerprint)) return failure("AMBIGUOUS_ROOM");
	if (first.status === 4) return failure("ROOM_OFFLINE");
	if (first.status !== 2) return failure("ROOM_STATE_UNKNOWN");
	const room = own(first.roomInfo, "room");
	const anchor = own(first.roomInfo, "anchor");
	const nickname = isRecord(anchor) && typeof own(anchor, "nickname") === "string" ? String(own(anchor, "nickname")) : "";
	const title = isRecord(room) && typeof own(room, "title") === "string" ? String(own(room, "title")) : "";
	const branches = [readBranch(first.roomInfo, "web_stream_url"), readBranch(first.roomInfo, "room.stream_url")].filter((branch) => branch !== null);
	return {
		webRid,
		roomId: first.roomId,
		anchorName: nickname.trim() ? nickname : `直播间 ${webRid}`,
		title,
		roomRecordId: first.recordId,
		branches
	};
}
function extractOriginCandidates(room, table, limits = DEFAULT_LIMITS) {
	const resolved = [];
	let sawSchemaError = false;
	for (const branch of room.branches) {
		const multi = unsupportedView(branch.pull);
		if (multi) return multi;
		const streamField = streamDataField(branch.pull);
		if (streamField === void 0) continue;
		const stream = resolveStreamData(streamField, table, limits, 0, /* @__PURE__ */ new Set());
		if (isFailure(stream)) {
			if (stream.code === "DATA_INCOMPLETE" || stream.code === "DATA_LIMIT_EXCEEDED") return stream;
			sawSchemaError = true;
			continue;
		}
		const streamId = readStreamId(stream);
		if (isFailure(streamId)) return streamId;
		resolved.push({
			branch,
			stream,
			streamId
		});
	}
	if (new Set(resolved.map((item) => item.streamId).filter((id) => id !== void 0)).size > 1) return failure("AMBIGUOUS_ROOM");
	const candidates = [];
	const reasons = [];
	for (const item of resolved) {
		const produced = candidatesFromBranch(room, item, limits);
		if (isFailure(produced)) return produced;
		candidates.push(...produced.candidates);
		reasons.push(...produced.reasons);
	}
	if (candidates.length === 0) {
		if (sawSchemaError && reasons.length === 0) return failure("SCHEMA_UNSUPPORTED");
		return failureFromReasons(reasons);
	}
	return {
		ok: true,
		candidates,
		warnings: []
	};
}
function candidatesFromBranch(room, item, limits) {
	const reasons = [];
	if (!isRecord(item.stream)) return {
		candidates: [],
		reasons: ["no-origin"]
	};
	const data = own(item.stream, "data");
	if (!isRecord(data) || !Object.hasOwn(data, "origin")) return {
		candidates: [],
		reasons: ["no-origin"]
	};
	const origin = own(data, "origin");
	if (!isRecord(origin)) return {
		candidates: [],
		reasons: ["no-origin"]
	};
	if (Object.keys(origin).some((key) => key !== "main" && key !== "backup")) return failure("UNSUPPORTED_STREAM");
	const main = own(origin, "main");
	if (!isRecord(main)) return {
		candidates: [],
		reasons: ["no-origin"]
	};
	if (originExplicitlyDisabled(item.branch.pull)) return {
		candidates: [],
		reasons: ["disabled"]
	};
	if (protectedMain(main)) return {
		candidates: [],
		reasons: ["encrypted"]
	};
	const hls = own(main, "hls");
	const flv = own(main, "flv");
	if (typeof hls !== "string" || hls.length === 0) {
		if (typeof flv === "string" && flv.length > 0) reasons.push("flv-only");
		else reasons.push("no-hls");
		return {
			candidates: [],
			reasons
		};
	}
	if (isAudioOnlyUrl(hls)) return {
		candidates: [],
		reasons: ["audio"]
	};
	const sdk = readSdk(main, limits);
	if (sdk === "bad") return {
		candidates: [],
		reasons: ["bad-sdk"]
	};
	if (sdk.codec === "unknown") return {
		candidates: [],
		reasons: ["codec"]
	};
	if (item.streamId && streamIds(hls).some((id) => id !== item.streamId)) return {
		candidates: [],
		reasons: ["stream-id"]
	};
	const validated = validateMediaUrl(hls, limits);
	if (!validated.ok) return {
		candidates: [],
		reasons: [validated.code === "UNSUPPORTED_CDN" ? "cdn" : "invalid-url"]
	};
	return {
		candidates: [{
			id: `pending:${item.branch.branch}:${sdk.codec}`,
			webRid: room.webRid,
			roomId: room.roomId,
			...item.streamId ? { streamId: item.streamId } : {},
			quality: "origin",
			protocol: "hls",
			codec: sdk.codec,
			url: validated.original,
			branch: item.branch.branch,
			metadata: {
				source: "page",
				...sdk.width !== void 0 ? { width: sdk.width } : {},
				...sdk.height !== void 0 ? { height: sdk.height } : {},
				...sdk.fps !== void 0 ? { fps: sdk.fps } : {},
				...sdk.bitrate !== void 0 ? { bitrate: sdk.bitrate } : {}
			},
			evidence: {
				roomRecordId: room.roomRecordId,
				...item.branch.streamRecordId ? { streamRecordId: item.branch.streamRecordId } : {},
				fieldPath: `${item.branch.fieldPath}.live_core_sdk_data.pull_data.stream_data.data.origin.main.hls`,
				qualityKey: "origin"
			}
		}],
		reasons
	};
}
function failureFromReasons(reasons) {
	if (reasons.includes("encrypted") || reasons.includes("codec")) return failure("UNSUPPORTED_STREAM");
	if (reasons.includes("flv-only")) return failure("HLS_UNAVAILABLE");
	if (reasons.includes("stream-id")) return failure("AMBIGUOUS_ROOM");
	if (reasons.includes("cdn")) return failure("UNSUPPORTED_CDN");
	if (reasons.includes("invalid-url")) return failure("INVALID_MEDIA_URL");
	return failure("ORIGIN_UNAVAILABLE");
}
function collectRoomHits(table, limits) {
	const found = [];
	let nodes = 0;
	for (const record of table.records.values()) {
		if (record.kind !== "json") continue;
		const stack = [{
			value: record.value,
			depth: 1
		}];
		while (stack.length > 0) {
			const frame = stack.pop();
			if (!frame) break;
			nodes += 1;
			if (nodes > limits.maxNodes) return failure("DATA_LIMIT_EXCEEDED");
			if (frame.depth > limits.maxDepth) return failure("DATA_LIMIT_EXCEEDED");
			const { value } = frame;
			if (!value || typeof value !== "object") continue;
			if (isRecord(value)) {
				const state = own(value, "state");
				const roomStore = isRecord(state) ? own(state, "roomStore") : void 0;
				const roomInfo = isRecord(roomStore) ? own(roomStore, "roomInfo") : void 0;
				if (isRecord(roomInfo)) found.push({
					recordId: record.id,
					roomInfo
				});
			}
			const children = Array.isArray(value) ? value : Object.keys(value).map((key) => own(value, key));
			for (const child of children) if (child && typeof child === "object") stack.push({
				value: child,
				depth: frame.depth + 1
			});
		}
	}
	const identified = [];
	for (const hit of found) identified.push({
		recordId: hit.recordId,
		roomInfo: hit.roomInfo,
		roomId: "",
		status: "missing",
		fingerprint: ""
	});
	return identified;
}
function identify(roomInfo, recordId) {
	const room = own(roomInfo, "room");
	const roomId = readId(own(roomInfo, "roomId"));
	const idStr = readId(isRecord(room) ? own(room, "id_str") : void 0);
	if (roomId === "invalid" || idStr === "invalid") return failure("SCHEMA_UNSUPPORTED");
	if (roomId && idStr && roomId !== idStr) return failure("AMBIGUOUS_ROOM");
	const statusValue = isRecord(room) ? own(room, "status") : void 0;
	const status = statusValue == null ? "missing" : statusValue === 2 ? 2 : statusValue === 4 ? 4 : "other";
	const fingerprint = JSON.stringify({
		roomId: roomId || idStr || "",
		status,
		web: pointer(streamDataField(own(roomInfo, "web_stream_url"))),
		room: pointer(streamDataField(isRecord(room) ? own(room, "stream_url") : void 0))
	});
	return {
		recordId,
		roomInfo,
		roomId: roomId || idStr || "",
		status,
		fingerprint
	};
}
function readBranch(roomInfo, branch) {
	const room = own(roomInfo, "room");
	const pull = branch === "web_stream_url" ? own(roomInfo, "web_stream_url") : isRecord(room) ? own(room, "stream_url") : void 0;
	if (!isRecord(pull)) return null;
	const streamData = streamDataField(pull);
	const streamRecordId = typeof streamData === "string" && /^\$[0-9a-f]+$/i.test(streamData) ? streamData.slice(1) : void 0;
	return {
		branch,
		fieldPath: branch === "web_stream_url" ? "state.roomStore.roomInfo.web_stream_url" : "state.roomStore.roomInfo.room.stream_url",
		...streamRecordId ? { streamRecordId } : {},
		pull
	};
}
function resolveStreamData(value, table, limits, depth, visited) {
	if (depth > limits.maxRefDepth) return failure("DATA_LIMIT_EXCEEDED");
	if (typeof value === "string" && /^\$[0-9a-f]+$/i.test(value)) {
		const id = value.slice(1);
		const key = id.toLowerCase();
		if (visited.has(key)) return failure("SCHEMA_UNSUPPORTED");
		const record = getFlightRecord(table, id);
		if (!record) return failure("DATA_INCOMPLETE");
		if (record.kind === "skipped") return failure("SCHEMA_UNSUPPORTED");
		visited.add(key);
		return resolveStreamData(record.kind === "text" ? record.text : record.value, table, limits, depth + 1, visited);
	}
	return unwrapLayers(value, limits, limits.maxJsonStringDepth);
}
function unwrapLayers(value, limits, layers) {
	let current = value;
	for (let index = 0; index < layers; index += 1) {
		if (typeof current !== "string") return current;
		if (!isJsonContainerText(current)) return current;
		const parsed = parseJsonValue(current, limits);
		if (isFailure(parsed)) return parsed;
		current = parsed;
	}
	if (typeof current === "string" && isJsonContainerText(current)) return failure("SCHEMA_UNSUPPORTED");
	return current;
}
function isJsonContainerText(value) {
	const trimmed = value.trimStart();
	return trimmed.startsWith("{") || trimmed.startsWith("[") || trimmed.startsWith("\"");
}
function readStreamId(stream) {
	if (!isRecord(stream)) return failure("SCHEMA_UNSUPPORTED");
	const common = own(stream, "common");
	if (!isRecord(common) || !Object.hasOwn(common, "stream")) return void 0;
	const streamId = own(common, "stream");
	if (typeof streamId !== "string" || streamId.length === 0 || streamId.length > 64) return failure("SCHEMA_UNSUPPORTED");
	return streamId;
}
function readSdk(main, limits) {
	if (!Object.hasOwn(main, "sdk_params") || own(main, "sdk_params") == null) return { codec: "unknown" };
	const raw = own(main, "sdk_params");
	let value;
	if (typeof raw === "string") {
		const parsed = parseJsonValue(raw, limits);
		if (isFailure(parsed)) return "bad";
		value = parsed;
	} else {
		const clean = sanitizeJson(raw, limits);
		if (isFailure(clean)) return "bad";
		value = clean;
	}
	if (!isRecord(value)) return "bad";
	const resolution = typeof own(value, "resolution") === "string" ? String(own(value, "resolution")).trim() : "";
	const match = /^(\d+)x(\d+)$/i.exec(resolution);
	const width = match ? bounded(Number(match[1]), 2, 7680) : void 0;
	const height = match ? bounded(Number(match[2]), 2, 7680) : void 0;
	return {
		codec: normalizeCodec(own(value, "VCodec")),
		...width !== void 0 ? { width } : {},
		...height !== void 0 ? { height } : {},
		...optionalNumber(own(value, "fps"), 480, "fps"),
		...optionalNumber(own(value, "vbitrate"), 5e8, "bitrate")
	};
}
function optionalNumber(value, max, key) {
	if (typeof value !== "number" || !Number.isFinite(value) || value <= 0 || value > max) return {};
	return { [key]: value };
}
function bounded(value, min, max) {
	if (!Number.isFinite(value) || value < min || value > max) return void 0;
	return value;
}
function originExplicitlyDisabled(pull) {
	const pullData = own(own(pull, "live_core_sdk_data"), "pull_data");
	const options = isRecord(pullData) ? own(pullData, "options") : void 0;
	const qualities = isRecord(options) ? own(options, "qualities") : void 0;
	if (!Array.isArray(qualities)) return false;
	return qualities.some((item) => {
		if (!isRecord(item) || own(item, "sdk_key") !== "origin") return false;
		const disable = own(item, "disable");
		return disable === true || disable === 1;
	});
}
function protectedMain(main) {
	if (own(main, "enableEncryption") === true) return true;
	return Object.keys(main).some((key) => {
		if (key === "enableEncryption" || !/drm|encrypt/i.test(key)) return false;
		const value = own(main, key);
		if (value === true || value === 1) return true;
		return typeof value === "string" && value.length > 0 && !/^(0|false|none|off)$/i.test(value);
	});
}
function unsupportedView(pull) {
	const pullDatas = own(pull, "pull_datas");
	if (Array.isArray(pullDatas) && pullDatas.length > 0) return failure("UNSUPPORTED_STREAM");
	if (isRecord(pullDatas) && Object.keys(pullDatas).length > 0) return failure("UNSUPPORTED_STREAM");
	return null;
}
function streamDataField(pull) {
	const pullData = own(own(pull, "live_core_sdk_data"), "pull_data");
	if (!isRecord(pullData) || !Object.hasOwn(pullData, "stream_data")) return void 0;
	return own(pullData, "stream_data");
}
function streamIds(raw) {
	try {
		return [...new URL(raw).pathname.matchAll(/stream-(\d+)/g)].flatMap((match) => match[1] ? [match[1]] : []);
	} catch {
		return [];
	}
}
function pointer(value) {
	if (typeof value === "string") return value;
	if (value === void 0) return "";
	try {
		return JSON.stringify(value);
	} catch {
		return "[unreadable]";
	}
}
function readId(value) {
	if (value == null) return "";
	if (typeof value !== "string" || value.length === 0 || value.length > 64) return "invalid";
	return value;
}
function isRecord(value) {
	return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}
function own(value, key) {
	if (!value || typeof value !== "object") return void 0;
	if (!Object.hasOwn(value, key)) return void 0;
	return value[key];
}

// ---- src/parser/inline-flight.ts ----
var CALLS = ["self.__pace_f.push", "window.__pace_f.push"];
function parseInlineFlight(scripts, limits) {
	if (!Array.isArray(scripts) || scripts.length > limits.maxChunks) return failure("DATA_LIMIT_EXCEEDED");
	const chunks = [];
	let total = 0;
	for (const script of scripts) {
		if (typeof script !== "string") return failure("SCHEMA_UNSUPPORTED");
		if (!script.includes("__pace_f.push")) continue;
		const extracted = extractPushChunks(script);
		if (!extracted.ok) return extracted;
		for (const chunk of extracted.chunks) {
			chunks.push(chunk);
			total += byteLength(chunk);
			if (chunks.length > limits.maxChunks || total > limits.maxTotalBytes) return failure("DATA_LIMIT_EXCEEDED");
		}
	}
	return {
		ok: true,
		chunks
	};
}
function extractPushChunks(script) {
	const chunks = [];
	let index = 0;
	let quote = null;
	while (index < script.length) {
		const char = script[index];
		if (quote) {
			if (char === "\\") {
				index += 2;
				continue;
			}
			if (char === quote) quote = null;
			index += 1;
			continue;
		}
		const comment = skipComment(script, index);
		if (isFailure(comment)) return comment;
		if (comment !== null) {
			index = comment;
			continue;
		}
		if (char === "\"" || char === "'") {
			quote = char;
			index += 1;
			continue;
		}
		if (char === "`") return failure("SCHEMA_UNSUPPORTED");
		const call = matchCall(script, index);
		if (!call) {
			index += 1;
			continue;
		}
		const parsed = readCall(script, index + call.length);
		if (!parsed) return failure("SCHEMA_UNSUPPORTED");
		for (const argument of parsed.args) {
			const values = acceptPushArgument(argument);
			if (values === null) return failure("SCHEMA_UNSUPPORTED");
			chunks.push(...values);
		}
		index = parsed.end;
	}
	if (quote) return failure("SCHEMA_UNSUPPORTED");
	return {
		ok: true,
		chunks
	};
}
function matchCall(script, index) {
	for (const call of CALLS) if (script.startsWith(call, index)) return call;
	return null;
}
function readCall(script, from) {
	let index = skipSpace(script, from);
	if (script[index] !== "(") return null;
	index += 1;
	const args = [];
	while (index < script.length) {
		index = skipSpace(script, index);
		if (script[index] === ")") return {
			args,
			end: index + 1
		};
		const start = index;
		const end = readValue(script, index);
		if (end < 0) return null;
		args.push(script.slice(start, end).trim());
		index = skipSpace(script, end);
		if (script[index] === ",") {
			index += 1;
			continue;
		}
		if (script[index] === ")") return {
			args,
			end: index + 1
		};
		return null;
	}
	return null;
}
function readValue(script, start) {
	let index = start;
	let paren = 0;
	let bracket = 0;
	let brace = 0;
	while (index < script.length) {
		const char = script[index];
		if (char === "\"" || char === "'") {
			const end = readString(script, index);
			if (end < 0) return -1;
			index = end;
			continue;
		}
		if (char === "`") return -1;
		if (char === "/" && script[index + 1] === "/") {
			index += 2;
			while (index < script.length && script[index] !== "\n") index += 1;
			continue;
		}
		if (char === "/" && script[index + 1] === "*") {
			index += 2;
			while (index < script.length && !(script[index] === "*" && script[index + 1] === "/")) index += 1;
			if (index >= script.length) return -1;
			index += 2;
			continue;
		}
		if (char === "(") {
			paren += 1;
			index += 1;
			continue;
		}
		if (char === ")") {
			if (paren === 0 && bracket === 0 && brace === 0) return index;
			paren -= 1;
			index += 1;
			continue;
		}
		if (char === "[") {
			bracket += 1;
			index += 1;
			continue;
		}
		if (char === "]") {
			bracket -= 1;
			index += 1;
			continue;
		}
		if (char === "{") {
			brace += 1;
			index += 1;
			continue;
		}
		if (char === "}") {
			brace -= 1;
			index += 1;
			continue;
		}
		if (char === "," && paren === 0 && bracket === 0 && brace === 0) return index;
		index += 1;
	}
	return -1;
}
function readString(script, start) {
	const quote = script[start];
	let index = start + 1;
	while (index < script.length) {
		const char = script[index];
		if (char === "\\") {
			index += 2;
			continue;
		}
		if (char === quote) return index + 1;
		index += 1;
	}
	return -1;
}
function acceptPushArgument(argument) {
	let value;
	try {
		value = JSON.parse(argument);
	} catch {
		return null;
	}
	if (isPaceTuple(value)) return [value[1]];
	if (!Array.isArray(value)) return null;
	if (isNonDataTuple(value)) return [];
	if (value.every((item) => Array.isArray(item))) {
		const chunks = [];
		for (const item of value) if (isPaceTuple(item)) chunks.push(item[1]);
		else if (!isNonDataTuple(item)) return null;
		return chunks;
	}
	return null;
}
function isNonDataTuple(value) {
	if (!Array.isArray(value)) return false;
	return value.length === 1 && value[0] === 0 || value.length === 2 && value[0] === 2;
}
function isPaceTuple(value) {
	return Array.isArray(value) && value.length >= 2 && value[0] === 1 && typeof value[1] === "string";
}
function skipSpace(script, index) {
	let cursor = index;
	while (cursor < script.length) {
		if (/\s/u.test(script[cursor] ?? "")) {
			cursor += 1;
			continue;
		}
		const comment = skipComment(script, cursor);
		if (comment === null) return cursor;
		if (isFailure(comment)) return -1;
		cursor = comment;
	}
	return cursor;
}
function skipComment(script, index) {
	if (script[index] !== "/") return null;
	const next = script[index + 1];
	if (next === "/") {
		let cursor = index + 2;
		while (cursor < script.length && !/[\n\r\u2028\u2029]/u.test(script[cursor] ?? "")) cursor += 1;
		return cursor;
	}
	if (next !== "*") return null;
	let cursor = index + 2;
	while (cursor < script.length && !(script[cursor] === "*" && script[cursor + 1] === "/")) cursor += 1;
	if (cursor >= script.length) return failure("SCHEMA_UNSUPPORTED");
	return cursor + 2;
}

// ---- src/parser/resolve-snapshot.ts ----
function resolveSnapshot(snapshot, webRid, limits = DEFAULT_LIMITS) {
	if (snapshot.schemaVersion !== 1) return failure("SCHEMA_UNSUPPORTED");
	if (snapshot.rscChunks.length > 0) {
		const primary = resolveChunks(snapshot.rscChunks, webRid, limits);
		if (!isFailure(primary) || snapshot.inlineScripts.length === 0 || !canFallback(primary)) return primary;
		const inline = resolveInline(snapshot.inlineScripts, webRid, limits);
		return isFailure(inline) ? primary : inline;
	}
	if (snapshot.inlineScripts.length > 0) return resolveInline(snapshot.inlineScripts, webRid, limits);
	if (snapshot.documentReadyState === "loading") return failure("PAGE_LOADING");
	return failure("SCHEMA_UNSUPPORTED");
}
function resolveInline(scripts, webRid, limits) {
	const inline = parseInlineFlight(scripts, limits);
	if (!inline.ok) return inline;
	if (inline.chunks.length === 0) return failure("SCHEMA_UNSUPPORTED");
	return resolveChunks(inline.chunks, webRid, limits);
}
function resolveChunks(chunks, webRid, limits) {
	const table = parseFlight(chunks, limits);
	if (isFailure(table)) return table;
	const room = findCurrentRoom(table, webRid, limits);
	if (isFailure(room)) return room;
	const extracted = extractOriginCandidates(room, table, limits);
	if (!extracted.ok) return extracted;
	const selected = selectOrigin(extracted.candidates);
	if (!selected.ok) return selected;
	return {
		ok: true,
		anchorName: room.anchorName,
		title: room.title,
		candidates: selected.candidates,
		selectedId: selected.selectedId,
		warnings: extracted.warnings
	};
}
function canFallback(result) {
	return result.code === "SCHEMA_UNSUPPORTED" || result.code === "DATA_INCOMPLETE";
}

// ---- App API ----
function extractDouyinOrigin(input) {
  var webRid = String((input && input.webRid) || "");
  if (!/^\d{1,32}$/.test(webRid)) return failure("UNSUPPORTED_PAGE");
  // input.paceRaw: window.__pace_f 的原始数组（WKWebView 里直接读到的）
  // 只取 [1, "字符串"] 这种数据块，和插件 capturePage 的过滤逻辑一致
  var rscChunks = [];
  var raw = (input && input.paceRaw) || [];
  for (var i = 0; i < raw.length; i++) {
    var item = raw[i];
    if (Array.isArray(item) && item.length >= 2 && item[0] === 1 && typeof item[1] === "string") {
      rscChunks.push(item[1]);
    }
  }
  // input.inlineScripts: 页面内联脚本里含 __pace_f.push 的脚本全文数组（备路）
  var inlineScripts = (input && input.inlineScripts) || [];
  var snapshot = {
    schemaVersion: 1,
    hrefBefore: "https://live.douyin.com/" + webRid,
    hrefAfter: "https://live.douyin.com/" + webRid,
    documentReadyState: "complete",
    capturedAt: Date.now(),
    rscChunks: rscChunks,
    inlineScripts: inlineScripts,
    sourceComplete: true
  };
  return resolveSnapshot(snapshot, webRid);
}

// Node 环境下导出，方便测试；JavaScriptCore 里直接调用全局函数即可。
if (typeof module !== "undefined" && module.exports) {
  module.exports = { extractDouyinOrigin: extractDouyinOrigin };
}
