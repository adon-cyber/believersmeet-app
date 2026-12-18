import flutterwaveDonationCheckout from '../lib/payment-api-handlers/flutterwave-donation-checkout.js';
import flutterwaveSubscriptionCheckout from '../lib/payment-api-handlers/flutterwave-subscription-checkout.js';
import flutterwaveVerify from '../lib/payment-api-handlers/flutterwave-verify.js';
import flutterwaveWebhook from '../lib/payment-api-handlers/flutterwave-webhook.js';
import givingPaymentOptions from '../lib/payment-api-handlers/giving-payment-options.js';
import paymentGatewaySettings from '../lib/payment-api-handlers/payment-gateway-settings.js';
import pesapalPlatformIpnSetup from '../lib/payment-api-handlers/pesapal-platform-ipn-setup.js';
import pesapalSubscriptionCheckout from '../lib/payment-api-handlers/pesapal-subscription-checkout.js';
import pesapalSubscriptionIpn from '../lib/payment-api-handlers/pesapal-subscription-ipn.js';
import pesapalSubscriptionVerify from '../lib/payment-api-handlers/pesapal-subscription-verify.js';
import subscriptionPaymentOptions from '../lib/payment-api-handlers/subscription-payment-options.js';

const HANDLERS = Object.freeze({
    'flutterwave-donation-checkout': flutterwaveDonationCheckout,
    'flutterwave-subscription-checkout': flutterwaveSubscriptionCheckout,
    'flutterwave-verify': flutterwaveVerify,
    'flutterwave-webhook': flutterwaveWebhook,
    'giving-payment-options': givingPaymentOptions,
    'payment-gateway-settings': paymentGatewaySettings,
    'pesapal-platform-ipn-setup': pesapalPlatformIpnSetup,
    'pesapal-subscription-checkout': pesapalSubscriptionCheckout,
    'pesapal-subscription-ipn': pesapalSubscriptionIpn,
    'pesapal-subscription-verify': pesapalSubscriptionVerify,
    'subscription-payment-options': subscriptionPaymentOptions
});

function first(value) {
    return Array.isArray(value) ? value[0] : value;
}

export default async function handler(req, res) {
    const name = String(first(req.query?.handler) || '').trim();
    const selected = HANDLERS[name];
    if (!selected) {
        res.setHeader('Cache-Control', 'no-store');
        return res.status(404).json({ success: false, error: 'Unknown payment API route.' });
    }
    // Keep the original query intact: Pesapal IPN and settings handlers
    // consume their provider/query parameters after Vercel rewrites the path.
    return selected(req, res);
}
