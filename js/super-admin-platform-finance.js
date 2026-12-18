(() => {
    "use strict";

    let loading = false;

    const getElement = (id) => document.getElementById(id);

    const setText = (id, value) => {
        const element = getElement(id);
        if (element) element.textContent = String(value ?? "—");
    };

    const formatDateTime = (value) => {
        if (!value) return "—";
        const date = new Date(value);
        if (Number.isNaN(date.getTime())) return "Date unavailable";
        return new Intl.DateTimeFormat("en-UG", {
            dateStyle: "medium",
            timeStyle: "short",
            timeZone: "Africa/Kampala"
        }).format(date);
    };

    const fiscalMonthLabel = (value) => {
        const month = Number(value);
        if (!Number.isInteger(month) || month < 1 || month > 12) return "Not configured";
        return new Intl.DateTimeFormat("en-UG", {
            month: "long",
            timeZone: "UTC"
        }).format(new Date(Date.UTC(2020, month - 1, 1)));
    };

    const setStatus = (message, state = "info") => {
        const status = getElement("platform-finance-review-status");
        if (!status) return;
        status.textContent = message;
        status.dataset.state = state;
    };

    const setLoading = (value) => {
        const button = getElement("platform-finance-review-refresh");
        if (!button) return;
        button.disabled = value;
        button.setAttribute("aria-busy", value ? "true" : "false");
        button.classList.toggle("opacity-60", value);
        button.classList.toggle("cursor-not-allowed", value);
    };

    const statusLabel = (value) => ({
        complete: "Complete",
        configured: "Configured",
        present: "Present",
        open_period_available: "Open period available",
        action_required: "Action required",
        not_configured: "Not configured"
    })[String(value || "").toLowerCase()] || "Needs review";

    const statusTone = (value) => {
        const key = String(value || "").toLowerCase();
        if (["complete", "configured", "present", "open_period_available"].includes(key)) return "positive";
        if (key === "action_required" || key === "not_configured") return "warning";
        return "neutral";
    };

    const appendReviewChecks = (checks) => {
        const list = getElement("platform-finance-review-checks");
        if (!list) return;
        list.replaceChildren();

        if (!Array.isArray(checks) || checks.length === 0) {
            const empty = document.createElement("p");
            empty.className = "text-sm text-slate-500";
            empty.textContent = "No setup checks were returned.";
            list.appendChild(empty);
            return;
        }

        checks.forEach((check) => {
            const item = document.createElement("article");
            item.className = "bm-platform-finance-review-check";

            const copy = document.createElement("div");
            copy.className = "min-w-0";

            const title = document.createElement("h4");
            title.className = "font-semibold text-slate-800";
            title.textContent = String(check?.key || "Review item")
                .replace(/_/g, " ")
                .replace(/\b\w/g, (letter) => letter.toUpperCase());

            const detail = document.createElement("p");
            detail.className = "mt-1 text-sm text-slate-600";
            detail.textContent = String(check?.detail || "No additional detail was supplied.");

            const badge = document.createElement("span");
            badge.className = "bm-platform-finance-chip";
            badge.dataset.state = statusTone(check?.status);
            badge.textContent = statusLabel(check?.status);

            copy.append(title, detail);
            item.append(copy, badge);
            list.appendChild(item);
        });
    };

    const appendRecentChanges = (changes) => {
        const list = getElement("platform-finance-review-history");
        if (!list) return;
        list.replaceChildren();

        if (!Array.isArray(changes) || changes.length === 0) {
            const empty = document.createElement("p");
            empty.className = "text-sm text-slate-500";
            empty.textContent = "No setup changes have been recorded yet.";
            list.appendChild(empty);
            return;
        }

        changes.forEach((change) => {
            const item = document.createElement("article");
            item.className = "bm-platform-finance-history-item";

            const meta = document.createElement("div");
            meta.className = "flex flex-wrap items-center gap-2";

            const action = document.createElement("span");
            action.className = "bm-platform-finance-chip";
            action.dataset.state = "neutral";
            action.textContent = String(change?.action || "CHANGE");

            const when = document.createElement("time");
            when.className = "text-xs text-slate-500";
            when.textContent = formatDateTime(change?.occurred_at);
            meta.append(action, when);

            const reason = document.createElement("p");
            reason.className = "mt-2 text-sm text-slate-700";
            reason.textContent = String(change?.reason || "Reason not recorded.");

            item.append(meta, reason);
            list.appendChild(item);
        });
    };

    const renderReview = (review) => {
        const setup = review?.setup || {};
        const currency = review?.functional_currency || {};
        const counts = review?.operational_counts || {};
        const approval = review?.approval_controls || {};

        setText("platform-finance-review-entity", setup.legal_entity_name || "Not configured");
        setText(
            "platform-finance-review-currency",
            currency.currency_code
                ? `${currency.currency_code} · ${currency.minor_unit_exponent !== null &&
                  currency.minor_unit_exponent !== undefined &&
                  Number.isInteger(Number(currency.minor_unit_exponent))
                    ? `${currency.minor_unit_exponent} decimal places`
                    : "precision unavailable"}`
                : "Not configured"
        );
        setText("platform-finance-review-timezone", setup.timezone_name || "Not configured");
        setText("platform-finance-review-fiscal-year", fiscalMonthLabel(setup.fiscal_year_start_month));
        setText(
            "platform-finance-review-fx-age",
            setup.fx_rate_max_age_days === null || setup.fx_rate_max_age_days === undefined
                ? "Not configured"
                : `${setup.fx_rate_max_age_days} days`
        );
        setText(
            "platform-finance-review-setup-state",
            String(setup.setup_status || "unknown").replace(/_/g, " ")
        );
        setText("platform-finance-review-posting", setup.posting_enabled === true ? "Enabled — investigate" : "Disabled");
        setText(
            "platform-finance-review-currency-validity",
            currency.is_enabled === true && currency.is_current_iso_currency === true
                ? "Enabled · current supported ISO currency"
                : "Currency needs verification"
        );

        setText(
            "platform-finance-review-currencies",
            `${Number(counts.enabled_currency_count || 0)} / ${Number(counts.provisioned_currency_count || 0)}`
        );
        setText("platform-finance-review-accounts", Number(counts.active_account_count || 0));
        setText("platform-finance-review-periods", Number(counts.open_period_count || 0));
        setText("platform-finance-review-rates", Number(counts.approved_fx_rate_count || 0));
        setText("platform-finance-review-journals", Number(counts.posted_journal_count || 0));

        appendReviewChecks(review?.review_checks);
        appendRecentChanges(review?.recent_setup_changes);

        const approvalMessage = approval.detail ||
            "This review is read-only. Setup approval and posting activation require separate controls.";
        setText("platform-finance-review-boundary", approvalMessage);
        setText("platform-finance-review-updated", `Snapshot generated ${formatDateTime(review?.generated_at)}`);
    };

    window.loadSuperAdminPlatformFinanceReview = async function () {
        if (loading) return;
        loading = true;
        setLoading(true);
        setStatus("Verifying the signed-in Super Admin session…", "info");

        try {
            const client = window.sbClient || window.supabaseClient;
            if (!client?.auth?.getSession) {
                throw new Error("The secure sign-in service is unavailable.");
            }

            const { data, error } = await client.auth.getSession();
            if (error) throw new Error("The current session could not be verified.");

            const token = data?.session?.access_token;
            if (typeof token !== "string" || !token.trim()) {
                throw new Error("A fresh signed-in session is required to view Platform Finance.");
            }

            const response = await window.fetch("/api/platform-finance/review", {
                method: "GET",
                credentials: "same-origin",
                cache: "no-store",
                headers: {
                    Authorization: `Bearer ${token}`,
                    Accept: "application/json"
                }
            });

            let payload = null;
            try {
                payload = await response.json();
            } catch {
                throw new Error("The Platform Finance review service returned an unreadable response.");
            }

            if (!response.ok || payload?.success !== true) {
                throw new Error(
                    typeof payload?.error === "string"
                        ? payload.error
                        : "Platform Finance review could not be loaded."
                );
            }

            if (!payload.review || typeof payload.review !== "object" || Array.isArray(payload.review)) {
                throw new Error("Platform Finance review returned an invalid snapshot.");
            }

            renderReview(payload.review);
            setStatus("Read-only Platform Finance review loaded successfully.", "success");
        } catch (error) {
            console.error("Super Admin Platform Finance review:", error);
            setStatus(error?.message || "Platform Finance review is temporarily unavailable.", "error");
        } finally {
            loading = false;
            setLoading(false);
        }
    };
})();
