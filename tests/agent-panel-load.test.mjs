import assert from "node:assert/strict";
import test from "node:test";
import { agentInputExpanded, agentInputLayout } from "../src/components/agent/utils.ts";
import { pickMailboxSenders } from "../src/lib/mailboxes/permissions.ts";

// line height 20 px, 24 px of padding and border
const metrics = { lineHeight: 20, spacing: 24 };

test("the assistant input grows with its text instead of scrolling", () => {
	assert.deepEqual(agentInputLayout({ ...metrics, contentHeight: 64 }), { height: 64, scroll: false, wraps: true });
});

test("one line of text keeps the assistant input on a single line", () => {
	assert.deepEqual(agentInputLayout({ ...metrics, contentHeight: 44 }), { height: 44, scroll: false, wraps: false });
});

test("the assistant input moves its buttons below the text once it wraps, and back only when emptied", () => {
	assert.equal(agentInputExpanded({ value: "", wraps: false, expanded: false }), false);
	assert.equal(agentInputExpanded({ value: "Hallo", wraps: false, expanded: false }), false);
	assert.equal(agentInputExpanded({ value: "Hallo", wraps: true, expanded: false }), true);
	assert.equal(agentInputExpanded({ value: "Hallo\n", wraps: false, expanded: false }), true);
	// The wider field may fit the text on one line again; staying expanded avoids flipping back and forth.
	assert.equal(agentInputExpanded({ value: "Hallo", wraps: false, expanded: true }), true);
	assert.equal(agentInputExpanded({ value: "", wraps: false, expanded: true }), false);
});

test("the assistant input never shrinks below one line", () => {
	assert.deepEqual(agentInputLayout({ ...metrics, contentHeight: 10 }), { height: 44, scroll: false, wraps: false });
});

test("the assistant input scrolls only past eight lines", () => {
	assert.deepEqual(agentInputLayout({ ...metrics, contentHeight: 184 }), { height: 184, scroll: false, wraps: true });
	assert.deepEqual(agentInputLayout({ ...metrics, contentHeight: 300 }), { height: 184, scroll: true, wraps: true });
});

const candidates = [
	{ id: "owner", name: "Owner", email: "o@x.de", disabled: false },
	{ id: "sender", name: "Sender", email: "s@x.de", disabled: false },
	{ id: "reader", name: "Reader", email: "r@x.de", disabled: false },
	{ id: "gone", name: "Gone", email: "g@x.de", disabled: true },
	{ id: "stranger", name: "Stranger", email: "x@x.de", disabled: false },
];
const delegated = [
	{ userId: "sender", permission: "send_on_behalf" },
	{ userId: "reader", permission: "read_only" },
	{ userId: "gone", permission: "full_access" },
];

test("reviewers of a shared mailbox are its owner and users who may send on its behalf", () => {
	const reviewers = pickMailboxSenders(candidates, { userId: "owner", type: "shared" }, delegated, true);
	assert.deepEqual(reviewers.map((reviewer) => reviewer.id), ["owner", "sender"]);
	assert.deepEqual(reviewers[0], { id: "owner", name: "Owner", email: "o@x.de" });
});

test("a personal mailbox has only its owner as reviewer", () => {
	assert.deepEqual(pickMailboxSenders(candidates, { userId: "owner", type: "personal" }, delegated, true).map((reviewer) => reviewer.id), ["owner"]);
});
