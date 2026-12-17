// Generates the fixed test vector embedded in PreviewDecryptorTests.swift.
//
// Usage: node shared/TarleMailKit/Tests/TMPushTests/make-vector.mjs
//
// The encrypt function below is a port of `encryptPreview` in the web repo
// (mail-tarle-native, src/lib/push/native-crypto.ts): ephemeral P-256 ECDH with the device
// public key, HKDF-SHA256 (random 16-byte salt, info "mailflare-push-v1") to an AES-256-GCM key,
// random 12-byte IV, ciphertext with the 16-byte tag appended, everything base64.
// Nothing is imported from that repo. The device key pair is generated fresh on each run, so
// running the script again yields a new vector; paste its output into the Swift test constants.

import { webcrypto as crypto } from "node:crypto";

const PUSH_HKDF_INFO = "mailflare-push-v1";

function toBase64(bytes) {
	return Buffer.from(bytes).toString("base64");
}

function fromBase64(value) {
	const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
	return new Uint8Array(Buffer.from(normalized, "base64"));
}

async function encryptPreview(devicePublicKey, plaintext) {
	const recipient = await crypto.subtle.importKey("raw", fromBase64(devicePublicKey), { name: "ECDH", namedCurve: "P-256" }, false, []);
	const ephemeral = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
	const shared = await crypto.subtle.deriveBits({ name: "ECDH", public: recipient }, ephemeral.privateKey, 256);
	const salt = crypto.getRandomValues(new Uint8Array(16));
	const iv = crypto.getRandomValues(new Uint8Array(12));
	const hkdf = await crypto.subtle.importKey("raw", shared, "HKDF", false, ["deriveKey"]);
	const key = await crypto.subtle.deriveKey(
		{ name: "HKDF", hash: "SHA-256", salt, info: new TextEncoder().encode(PUSH_HKDF_INFO) },
		hkdf,
		{ name: "AES-GCM", length: 256 },
		false,
		["encrypt"],
	);
	const ciphertext = await crypto.subtle.encrypt({ name: "AES-GCM", iv }, key, plaintext);
	const epk = new Uint8Array(await crypto.subtle.exportKey("raw", ephemeral.publicKey));
	return { epk: toBase64(epk), salt: toBase64(salt), iv: toBase64(iv), ct: toBase64(new Uint8Array(ciphertext)) };
}

const device = await crypto.subtle.generateKey({ name: "ECDH", namedCurve: "P-256" }, true, ["deriveBits"]);
const jwk = await crypto.subtle.exportKey("jwk", device.privateKey);
const publicKey = toBase64(new Uint8Array(await crypto.subtle.exportKey("raw", device.publicKey)));

// Same shape as buildApnsPayload in native.ts.
const preview = { from: '"Ada Lovelace" <ada@example.com>', fromName: "Ada Lovelace", subject: "Analytical Engine: Notes", messageId: "msg_01HZX3VECTOR" };
const enc = await encryptPreview(publicKey, new TextEncoder().encode(JSON.stringify(preview)));

console.log(JSON.stringify({
	devicePrivateKeyRaw: toBase64(fromBase64(jwk.d)),
	devicePublicKey: publicKey,
	preview,
	enc,
}, null, 2));
