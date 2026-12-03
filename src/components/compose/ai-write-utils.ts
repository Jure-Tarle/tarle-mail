import { htmlToPlainText, textToHtml } from "./rich-text-utils";

const SIGNATURE_OPEN = '<div data-tarle-mail-signature="1">';

/** Splits the composer HTML into the text the user wrote and the mailbox signature block after it. */
export function splitComposerSignature(html: string): { body: string; signature: string } {
	const index = html.lastIndexOf(SIGNATURE_OPEN);
	return index < 0 ? { body: html, signature: "" } : { body: html.slice(0, index), signature: html.slice(index) };
}

/** The written text without the signature, as plain text for the model. */
export function composerBodyText(html: string): string {
	return htmlToPlainText(splitComposerSignature(html).body);
}

/** Replaces the written text with the generated text and keeps the signature where it was. */
export function replaceComposerBody(html: string, text: string): string {
	const { signature } = splitComposerSignature(html);
	const paragraphs = text.replace(/\r\n?/g, "\n").trim().split(/\n{2,}/).map((paragraph) => textToHtml(paragraph)).join("<div><br></div>");
	return `${paragraphs}${signature}`;
}
