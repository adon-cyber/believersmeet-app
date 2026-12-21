const test = require("node:test");
const assert = require("node:assert/strict");
const fs = require("node:fs");
const path = require("node:path");

const billingJs = fs.readFileSync(
    path.join(__dirname, "../js/super-admin-billing.js"),
    "utf8"
);
const superAdminHtml = fs.readFileSync(
    path.join(__dirname, "../super-admin.html"),
    "utf8"
);

test("Super Admin billing tables label internal-test classification, not gateway environment", () => {
    assert.match(billingJs, /const recordTypeBadge = \(isInternalTest\)/);
    assert.match(billingJs, />INTERNAL TEST<\/span>/);
    assert.match(billingJs, />STANDARD<\/span>/);
    assert.doesNotMatch(billingJs, /environmentBadge/);
    assert.doesNotMatch(billingJs, /text-xs font-bold">LIVE<\/span>/);
    assert.equal(
        (superAdminHtml.match(/Record Type<\/th>/g) || []).length,
        3
    );
    assert.doesNotMatch(superAdminHtml, />Environment<\/th>/);
});

test("Super Admin collection panel replaces a generic New User placeholder", () => {
    assert.match(billingJs, /ownerName\.toLowerCase\(\) === "new user"/);
    assert.match(billingJs, /"BelieversMeet Super Admin"/);
});
