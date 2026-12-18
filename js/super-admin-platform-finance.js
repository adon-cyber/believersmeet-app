(() => {
    "use strict";

    let loading = false;
    let mutating = false;
    let currentReview = null;
    let initialized = false;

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

    const setFormStatus = (message, state = "info") => {
        const status = getElement("platform-finance-setup-form-status");
        if (!status) return;
        status.textContent = message;
        status.dataset.state = state;
    };

    const setApprovalStatus = (message, state = "info") => {
        const status = getElement("platform-finance-approval-status");
        if (!status) return;
        status.textContent = message;
        status.dataset.state = state;
    };

    const setLoading = (value) => {
        const button = getElement("platform-finance-review-refresh");
        if (!button) return;
        button.disabled = value || mutating;
        button.setAttribute("aria-busy", value ? "true" : "false");
        button.classList.toggle("opacity-60", value || mutating);
        button.classList.toggle("cursor-not-allowed", value || mutating);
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

    const getAccessToken = async () => {
        const client = window.sbClient || window.supabaseClient;
        if (!client?.auth?.getSession) {
            throw new Error("The secure sign-in service is unavailable.");
        }

        const { data, error } = await client.auth.getSession();
        if (error) throw new Error("The current session could not be verified.");

        const token = data?.session?.access_token;
        if (typeof token !== "string" || !token.trim()) {
            throw new Error("A fresh signed-in session is required to manage Platform Finance.");
        }
        return token;
    };

    const requestJson = async (url, options = {}) => {
        const token = await getAccessToken();
        const response = await window.fetch(url, {
            ...options,
            credentials: "same-origin",
            cache: "no-store",
            headers: {
                Accept: "application/json",
                Authorization: `Bearer ${token}`,
                ...(options.body ? { "Content-Type": "application/json" } : {}),
                ...(options.headers || {})
            }
        });

        let payload;
        try {
            payload = await response.json();
        } catch {
            throw new Error("The Platform Finance service returned an unreadable response.");
        }

        if (!response.ok || payload?.success !== true) {
            throw new Error(
                typeof payload?.error === "string"
                    ? payload.error
                    : "The Platform Finance request could not be completed."
            );
        }
        return payload;
    };

    const populateSetupForm = (setup) => {
        const form = getElement("platform-finance-setup-form");
        if (!form || form.dataset.dirty === "true") return;

        const entity = getElement("platform-finance-setup-entity-input");
        const timezone = getElement("platform-finance-setup-timezone-input");
        const fiscal = getElement("platform-finance-setup-fiscal-month");
        const fxAge = getElement("platform-finance-setup-fx-age");

        if (entity) entity.value = setup?.legal_entity_name || "";
        if (timezone) timezone.value = setup?.timezone_name || "";
        if (fiscal) fiscal.value = setup?.fiscal_year_start_month == null
            ? ""
            : String(setup.fiscal_year_start_month);
        if (fxAge) fxAge.value = setup?.fx_rate_max_age_days == null
            ? ""
            : String(setup.fx_rate_max_age_days);
    };

    const isSetupFormBlocked = (review = currentReview) => {
        const setup = review?.setup || {};
        const counts = review?.operational_counts || {};
        const confirmation = review?.setup_approval || {};
        const pendingFromAnotherIdentity = confirmation.status === "pending" &&
            confirmation.submitted_by_is_viewer !== true;

        return setup.setup_status === "suspended" ||
            Number(counts.posted_journal_count || 0) > 0 ||
            pendingFromAnotherIdentity;
    };

    const renderSetupFormState = (setup, counts) => {
        const form = getElement("platform-finance-setup-form");
        const submit = getElement("platform-finance-setup-submit");
        if (!form || !submit) return;

        const blocked = isSetupFormBlocked() || mutating;
        Array.from(form.elements).forEach((control) => {
            control.disabled = blocked;
        });
        if (blocked) {
            const confirmation = currentReview?.setup_approval || {};
            const message = setup?.setup_status === "suspended"
                ? "Setup is suspended; a separate recovery process is required."
                : Number(counts?.posted_journal_count || 0) > 0
                    ? "Configuration editing is locked because platform journals have already been posted."
                    : confirmation.status === "pending"
                        ? "This setup belongs to a different Super Admin identity and cannot be changed from this session."
                        : "Configuration editing is unavailable.";
            setFormStatus(message, "warning");
        }
        updateDecisionButtons();
    };

    const renderApprovalSummary = (review) => {
        const summary = getElement("platform-finance-approval-summary");
        const confirmation = review?.setup_approval || {};
        if (!summary) return;
        summary.replaceChildren();

        const addLine = (text, className = "") => {
            const line = document.createElement("p");
            if (className) line.className = className;
            line.textContent = text;
            summary.appendChild(line);
        };

        const status = String(confirmation.status || "not_submitted");
        if (status === "pending") {
            addLine(
                confirmation.revision_no
                    ? `Awaiting your confirmation · Revision ${confirmation.revision_no}`
                    : "Awaiting your confirmation",
                "font-semibold text-slate-900"
            );
            addLine(`Saved: ${formatDateTime(confirmation.submitted_at)}`);
            addLine(`Change reason: ${confirmation.change_reason || "Not provided"}`);
            addLine("You saved this setup. Review the configuration and provide a separate confirmation reason below. This is an audited single-operator decision, not independent maker/checker.");
        } else if (status === "approved") {
            addLine("Configuration confirmed by the sole Super Admin", "font-semibold text-emerald-800");
            addLine(`Confirmed: ${formatDateTime(confirmation.approved_at)}`);
            addLine(`Confirmation reason: ${confirmation.approval_reason || "Not provided"}`);
            addLine("Journal posting remains disabled.");
        } else if (status === "rejected") {
            addLine("Setup draft cancelled by the sole Super Admin", "font-semibold text-amber-900");
            addLine(`Cancelled: ${formatDateTime(confirmation.rejected_at)}`);
            addLine(`Cancellation reason: ${confirmation.rejection_reason || "Not provided"}`);
            addLine("Update the configuration and save a new revision if required.");
        } else if (status === "superseded") {
            addLine("The previous setup snapshot was superseded by a newer configuration.", "font-semibold text-slate-900");
        } else {
            addLine("No setup confirmation is pending.", "font-semibold text-slate-900");
            addLine("Save the platform finance configuration above, review it, then confirm it here.");
        }
    };

    const updateDecisionButtons = () => {
        const confirmation = currentReview?.setup_approval || {};
        const requestId = typeof confirmation.setup_approval_id === "string" &&
            confirmation.setup_approval_id.length > 0;
        const reason = getElement("platform-finance-approval-decision-reason");
        const hasReason = Boolean(reason?.value?.trim());
        const form = getElement("platform-finance-setup-form");
        const savedSnapshotIsCurrent = form?.dataset.dirty !== "true";
        const ownsPendingSnapshot = confirmation.submitted_by_is_viewer === true;
        const canConfirm = ownsPendingSnapshot && confirmation.approval_action_available === true &&
            requestId && hasReason && savedSnapshotIsCurrent && !mutating;
        const canCancel = ownsPendingSnapshot && confirmation.rejection_action_available === true &&
            requestId && hasReason && savedSnapshotIsCurrent && !mutating;

        const confirm = getElement("platform-finance-approval-approve");
        const cancel = getElement("platform-finance-approval-reject");
        if (confirm) confirm.disabled = !canConfirm;
        if (cancel) cancel.disabled = !canCancel;
    };

    const renderReview = (review) => {
        currentReview = review;
        const setup = review?.setup || {};
        const currency = review?.functional_currency || {};
        const counts = review?.operational_counts || {};
        const approvalControls = review?.approval_controls || {};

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
        populateSetupForm(setup);
        renderSetupFormState(setup, counts);
        renderApprovalSummary(review);
        updateDecisionButtons();

        const approvalMessage = approvalControls.detail ||
            "The sole Super Admin saves, reviews and confirms platform finance configuration. Confirmation never enables posting.";
        setText("platform-finance-review-boundary", approvalMessage);
        setText("platform-finance-review-updated", `Snapshot generated ${formatDateTime(review?.generated_at)}`);

        if (setup?.setup_status === "ready") {
            setApprovalStatus("The sole Super Admin confirmed the configuration. Journal posting is still disabled.", "success");
        } else if (review?.setup_approval?.status === "pending") {
            setApprovalStatus(
                review.setup_approval.submitted_by_is_viewer === true
                    ? "Your saved configuration is awaiting your confirmation."
                    : "This pending setup belongs to a different Super Admin identity and cannot be confirmed here.",
                "info"
            );
        } else if (review?.setup_approval?.status === "rejected") {
            setApprovalStatus("The setup draft was cancelled. You may update the configuration and save a new revision.", "warning");
        } else {
            setApprovalStatus("Save the setup, review the snapshot and record your confirmation with a reason.", "info");
        }
    };

    const setMutationState = (value) => {
        mutating = value;
        const form = getElement("platform-finance-setup-form");
        const submit = getElement("platform-finance-setup-submit");
        if (submit) submit.disabled = value || isSetupFormBlocked();
        const refresh = getElement("platform-finance-review-refresh");
        if (refresh) refresh.disabled = value || loading;
        const reason = getElement("platform-finance-approval-decision-reason");
        if (reason) reason.disabled = value;
        if (form) {
            const shouldDisableForm = value || isSetupFormBlocked();
            Array.from(form.elements).forEach((control) => {
                control.disabled = shouldDisableForm;
            });
        }
        updateDecisionButtons();
    };

    const loadReview = async () => {
        if (loading) return;
        loading = true;
        setLoading(true);
        setStatus("Verifying the signed-in Super Admin session…", "info");

        try {
            const payload = await requestJson("/api/platform-finance/review", {
                method: "GET"
            });
            if (!payload.review || typeof payload.review !== "object" || Array.isArray(payload.review)) {
                throw new Error("Platform Finance review returned an invalid snapshot.");
            }

            renderReview(payload.review);
            setStatus("Platform Finance review loaded successfully.", "success");
        } catch (error) {
            console.error("Super Admin Platform Finance review:", error);
            setStatus(error?.message || "Platform Finance review is temporarily unavailable.", "error");
        } finally {
            loading = false;
            setLoading(false);
            updateDecisionButtons();
        }
    };

    const submitSetup = async (event) => {
        event.preventDefault();
        if (mutating) return;
        if (isSetupFormBlocked()) {
            setFormStatus("Another Super Admin has a pending request to decide, or setup editing is otherwise locked.", "warning");
            return;
        }

        const entityName = getElement("platform-finance-setup-entity-input")?.value?.trim() || "";
        const timezoneName = getElement("platform-finance-setup-timezone-input")?.value?.trim() || "";
        const fiscalValue = getElement("platform-finance-setup-fiscal-month")?.value || "";
        const fxAgeValue = getElement("platform-finance-setup-fx-age")?.value ?? "";
        const changeReason = getElement("platform-finance-setup-change-reason")?.value?.trim() || "";

        const fxAge = String(fxAgeValue).trim() === "" ? null : Number(fxAgeValue);
        const fiscalMonth = Number(fiscalValue);

        if (!entityName || entityName.length > 200 ||
            !timezoneName || timezoneName.length > 100 ||
            !Number.isInteger(fiscalMonth) || fiscalMonth < 1 || fiscalMonth > 12 ||
            (fxAge !== null && (!Number.isInteger(fxAge) || fxAge < 0 || fxAge > 365)) ||
            !changeReason || changeReason.length > 500) {
            setFormStatus("Check each required field and provide a reason of up to 500 characters.", "warning");
            return;
        }

        setMutationState(true);
        setFormStatus("Saving the platform finance configuration for your review…", "info");
        setStatus("Saving a reasoned setup snapshot…", "info");

        try {
            const payload = await requestJson("/api/platform-finance/settings", {
                method: "POST",
                body: JSON.stringify({
                    action: "submit",
                    legal_entity_name: entityName,
                    timezone_name: timezoneName,
                    fiscal_year_start_month: fiscalMonth,
                    fx_rate_max_age_days: fxAge,
                    change_reason: changeReason
                })
            });

            const form = getElement("platform-finance-setup-form");
            if (form) {
                form.dataset.dirty = "false";
                getElement("platform-finance-setup-change-reason").value = "";
            }
            setFormStatus(
                payload.setup?.approval_status === "pending"
                    ? "Configuration saved. Review the snapshot and confirm it below."
                    : "Platform finance configuration was saved.",
                "success"
            );
            setStatus("Setup submission saved. Refreshing the review snapshot…", "success");
            await loadReview();
        } catch (error) {
            console.error("Platform Finance setup submission:", error);
            setFormStatus(error?.message || "Setup could not be submitted.", "error");
            setStatus("Platform Finance setup submission failed.", "error");
        } finally {
            setMutationState(false);
            updateDecisionButtons();
        }
    };

    const decideSetup = async (action) => {
        if (mutating || !["confirm", "cancel"].includes(action)) return;

        const confirmation = currentReview?.setup_approval || {};
        const requestId = confirmation.setup_approval_id;
        const decisionReason = getElement("platform-finance-approval-decision-reason")?.value?.trim() || "";
        const available = confirmation.submitted_by_is_viewer === true && (
            action === "confirm"
                ? confirmation.approval_action_available === true
                : confirmation.rejection_action_available === true
        );

        if (!requestId || !available) {
            setApprovalStatus("Only the sole Super Admin who saved this setup can confirm or cancel it.", "warning");
            return;
        }
        if (!decisionReason || decisionReason.length > 500) {
            setApprovalStatus("Provide a reason of 1–500 characters before confirming or cancelling this setup.", "warning");
            return;
        }

        setMutationState(true);
        setApprovalStatus(
            action === "confirm" ? "Recording your setup confirmation…" : "Cancelling your pending setup draft…",
            "info"
        );
        setStatus("Recording a reasoned single-Super-Admin confirmation…", "info");

        try {
            await requestJson("/api/platform-finance/settings", {
                method: "POST",
                body: JSON.stringify({
                    action,
                    setup_approval_id: requestId,
                    decision_reason: decisionReason
                })
            });

            const reason = getElement("platform-finance-approval-decision-reason");
            if (reason) reason.value = "";
            setApprovalStatus(
                action === "confirm"
                    ? "Configuration confirmed by the sole Super Admin. Journal posting remains disabled."
                    : "Setup draft cancelled by the sole Super Admin. Posting remains disabled.",
                action === "confirm" ? "success" : "warning"
            );
            await loadReview();
        } catch (error) {
            console.error("Platform Finance setup confirmation:", error);
            setApprovalStatus(error?.message || "The setup confirmation could not be recorded.", "error");
            setStatus("Platform Finance confirmation failed.", "error");
        } finally {
            setMutationState(false);
            updateDecisionButtons();
        }
    };

    const initialize = () => {
        if (initialized) return;
        initialized = true;

        const form = getElement("platform-finance-setup-form");
        if (form) {
            form.addEventListener("input", () => {
                form.dataset.dirty = "true";
                updateDecisionButtons();
            });
            form.addEventListener("change", () => {
                form.dataset.dirty = "true";
                updateDecisionButtons();
            });
            form.addEventListener("submit", submitSetup);
        }

        const decisionReason = getElement("platform-finance-approval-decision-reason");
        if (decisionReason) decisionReason.addEventListener("input", updateDecisionButtons);

        const confirm = getElement("platform-finance-approval-approve");
        if (confirm) confirm.addEventListener("click", () => decideSetup("confirm"));

        const cancel = getElement("platform-finance-approval-reject");
        if (cancel) cancel.addEventListener("click", () => decideSetup("cancel"));
    };

    window.loadSuperAdminPlatformFinanceReview = loadReview;

    if (document.readyState === "loading") {
        document.addEventListener("DOMContentLoaded", initialize, { once: true });
    } else {
        initialize();
    }
})();
