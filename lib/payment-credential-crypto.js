import { createCipheriv, createDecipheriv, randomBytes } from 'node:crypto';

function encryptionKey() {
    const configured = String(process.env.PAYMENT_CREDENTIALS_ENCRYPTION_KEY || '').trim();
    if (!configured) {
        throw new Error('PAYMENT_CREDENTIALS_ENCRYPTION_KEY is not configured for this Vercel environment.');
    }

    let key;
    if (/^[a-f0-9]{64}$/i.test(configured)) {
        key = Buffer.from(configured, 'hex');
    } else {
        key = Buffer.from(configured, 'base64url');
    }

    if (key.length !== 32) {
        throw new Error('PAYMENT_CREDENTIALS_ENCRYPTION_KEY must decode to exactly 32 bytes.');
    }
    return key;
}

export function encryptPaymentCredential(value) {
    const plaintext = String(value || '');
    if (!plaintext) throw new Error('A non-empty payment credential is required.');

    const iv = randomBytes(12);
    const cipher = createCipheriv('aes-256-gcm', encryptionKey(), iv);
    const ciphertext = Buffer.concat([
        cipher.update(plaintext, 'utf8'),
        cipher.final()
    ]);
    const tag = cipher.getAuthTag();

    return [
        iv.toString('base64url'),
        tag.toString('base64url'),
        ciphertext.toString('base64url')
    ].join('.');
}

export function decryptPaymentCredential(envelope) {
    const parts = String(envelope || '').split('.');
    if (parts.length !== 3) throw new Error('Stored payment credential has an invalid encrypted format.');

    const [ivPart, tagPart, ciphertextPart] = parts;
    const iv = Buffer.from(ivPart, 'base64url');
    const tag = Buffer.from(tagPart, 'base64url');
    const ciphertext = Buffer.from(ciphertextPart, 'base64url');

    if (iv.length !== 12 || tag.length !== 16 || ciphertext.length === 0) {
        throw new Error('Stored payment credential is not a valid AES-256-GCM envelope.');
    }

    const decipher = createDecipheriv('aes-256-gcm', encryptionKey(), iv);
    decipher.setAuthTag(tag);
    return Buffer.concat([
        decipher.update(ciphertext),
        decipher.final()
    ]).toString('utf8');
}
