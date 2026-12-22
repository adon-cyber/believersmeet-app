-- Restore the six exact Singles Corner consent documents that were
-- published in Staging before the owner-directed approval workflow migration.
-- Content, titles, SHA-256 hashes, versions and original publication/creation
-- timestamps are retained verbatim. The following migration records the
-- separately authorised owner-directed approval events.
--
-- These are the existing 0.3-draft documents, including the Privacy Notice's
-- existing publication placeholders; this migration does not rewrite or
-- certify their legal content.

BEGIN;

SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '90s';

DO $preflight$
DECLARE
    v_existing integer;
BEGIN
    IF to_regclass('public.singles_consent_documents') IS NULL THEN
        RAISE EXCEPTION 'Singles consent seed requires public.singles_consent_documents.';
    END IF;

    SELECT count(*)
      INTO v_existing
      FROM public.singles_consent_documents
     WHERE consent_type IN (
        'singles_participation',
        'profile_discovery',
        'faith_data_processing',
        'profile_photos_processing',
        'terms_acceptance',
        'privacy_notice'
     )
       AND document_version = '0.3-draft';

    IF v_existing <> 0 THEN
        RAISE EXCEPTION 'Singles Corner 0.3-draft documents already exist; reconcile seed data before replaying this migration.';
    END IF;
END;
$preflight$;

INSERT INTO public.singles_consent_documents (
    id,
    consent_type,
    document_version,
    document_title,
    document_body,
    document_sha256,
    is_published,
    is_current,
    published_at,
    created_at
) VALUES
    ('7337cd9b-44fe-4e1e-a3db-530fdea9a55d'::uuid, 'singles_participation', '0.3-draft', 'Singles Corner Participation Consent', 'I am choosing to participate in BelieversMeet Singles Corner. I confirm that I am at least 18 years old and that the BelieversMeet account I am using is my own.

I understand that Singles Corner is intended to help adult members of the Christian community connect respectfully. I will provide information that is truthful to the best of my knowledge, keep my account credentials private, and use the service lawfully and respectfully.

I understand that:

- I do not have to create a Singles Corner profile to continue using other parts of BelieversMeet.
- Creating or activating a Singles Corner profile requires separate participation, faith-data-processing, Terms and Privacy consents. Profile discovery is a separate opt-in and is not required for private profile creation or activation.
- I can pause my profile or withdraw a required core Singles Corner consent. Withdrawal of participation, faith-data-processing, Terms or Privacy consent pauses the profile. Withdrawal of a future profile-discovery opt-in disables discovery without necessarily pausing the private profile. Neither action by itself closes my main BelieversMeet account.
- I can use the available block and report tools to raise concerns about another participant.
- BelieversMeet may review reports and profile content, apply moderation measures, or restrict a profile where reasonably necessary to protect members or enforce the Singles Corner rules.
- Participation does not guarantee that I will meet a compatible person, receive a response, form a relationship, or be safe from all misconduct by other users.

I have read the Singles Corner Privacy Notice and Terms of Use presented with this consent. I understand that those documents explain the information involved, the service rules, and how to contact BelieversMeet about privacy matters.

**My affirmative choice:** By selecting **“I agree to participate in Singles Corner”**, I confirm that I have read and understood this participation consent and choose to participate.', '361c6fa302cd57414bc2a35c84e4ef73e9b25c5cb29d0cf12373a0930cf69225', TRUE, TRUE, TIMESTAMPTZ '2026-12-03 08:22:28.103433+00', TIMESTAMPTZ '2026-12-03 08:22:10.76447+00'),
    ('50a79492-9a2c-43c9-bc60-1ee96953bb82'::uuid, 'profile_discovery', '0.3-draft', 'Singles Corner Profile Discovery Consent', 'I understand that profile discovery allows eligible adult Singles Corner participants to find and view profile information that another participant has chosen to make discoverable.

When I choose to enable the future discovery feature, I consent to BelieversMeet processing only the profile information that the Singles Corner interface specifically identifies as discoverable, for the purpose of presenting my profile to eligible, signed-in Singles Corner participants and allowing them to consider whether to connect with me. This is a separate opt-in and is not required to create or activate a private profile.

I understand and agree that:

1. **Field-level explanation comes first.** Before discovery is switched on, BelieversMeet must show me the exact profile fields that will be visible, explain who can see each field, and provide the available visibility controls. This consent does not authorise disclosure of fields that the interface has not identified as discoverable.
2. **No public-directory permission.** This consent is for the Singles Corner discovery audience described above. It is not permission to publish my profile on the open internet, make it searchable by public search engines, or add it to the general church/member directory.
3. **Discovery is not yet live.** At the date of this draft, the discovery feature has not been released. BelieversMeet should request this consent only when I choose to enable discovery, after showing me the exact profile fields, eligible audience, visibility controls and consequences. Private profile creation and activation do not require discovery consent. My profile must not be shown to other members until the discovery feature, field-level explanation, access controls and safety tests are complete.
4. **Photos are separate.** This consent does not replace the separate photo-processing consent. A photo may only be processed and made visible in accordance with the photo consent, moderation status and the photo-visibility explanation shown in the service.
5. **My controls.** I can withdraw this discovery consent or pause my profile. If I withdraw discovery consent, BelieversMeet must disable future discovery access to my profile within the system; this alone does not have to pause my private profile. Copies or information already viewed, copied or independently retained by another participant may not be recoverable by BelieversMeet.
6. **Safety limits.** BelieversMeet will apply access controls intended to limit discovery to eligible participants and to respect blocks and profile status. No online service can guarantee that another participant will not misuse information they are legitimately shown.

**My affirmative choice:** By selecting **“I agree to profile discovery”**, I consent to the processing and member visibility described above, subject to the field-level explanation and controls that must be presented before discovery is enabled.', '08509fa169ddf520911763b0ef570811259a0585e24d05ef3a7553670cbeadc2', TRUE, TRUE, TIMESTAMPTZ '2026-12-03 08:22:28.103084+00', TIMESTAMPTZ '2026-12-03 08:22:10.769492+00'),
    ('b3ab338d-60bb-4c1e-9f15-fba7c4330c64'::uuid, 'faith_data_processing', '0.3-draft', 'Explicit Consent to Process Christian Faith Information', 'BelieversMeet is asking whether I make a voluntary Christian faith declaration for the purpose of participating in its Christian-focused Singles Corner service.

I understand that information about my religious beliefs is specially protected personal data under Uganda''s Data Protection and Privacy Act, 2019. By making the declaration and selecting the consent below, I expressly agree that BelieversMeet may collect and process that information for these limited purposes:

- to record the Christian declaration I make;
- to determine whether I meet the faith-related eligibility conditions for an active Singles Corner profile;
- to operate and protect the Christian-focused Singles Corner experience; and
- to administer my profile, including pausing it if I withdraw this consent.

I understand that:

- BelieversMeet must not infer my faith from unrelated information or treat this consent as permission to use my religious-belief information for unrelated advertising or unrelated services.
- The declaration is about what I choose to state. It is not a theological assessment or a guarantee that BelieversMeet has independently verified my beliefs.
- Under the current Singles Corner product rules, an active private Singles Corner profile requires an affirmative Christian declaration and this consent. I may decline or later withdraw this consent, but my Singles Corner profile will not remain active and will be paused. I may continue using other BelieversMeet features, subject to their terms.
- I may withdraw this consent through the Singles Corner controls or by contacting **adoniakasango@gmail.com**. Withdrawal must stop future processing that depends on this consent, subject to any processing that the law permits or requires BelieversMeet to continue. It will also remove the active Christian declaration and pause the Singles Corner profile as described above.
- BelieversMeet will restrict access to this information to personnel and systems that need it for the stated purposes, subject to the final access and security design.

**My affirmative choice:** By selecting **“I expressly consent to processing my Christian faith information”**, I give my explicit consent to the specific processing described in this document.', 'b85624deb4542275a7aafee813e86af35dc472d243b2abb6b66f4a36cc189963', TRUE, TRUE, TIMESTAMPTZ '2026-12-03 08:22:28.097845+00', TIMESTAMPTZ '2026-12-03 08:22:10.769867+00'),
    ('6e93cec9-ee07-4758-9e0e-ab6f8193775c'::uuid, 'profile_photos_processing', '0.3-draft', 'Singles Corner Profile Photo Processing Consent', 'Uploading a photo to Singles Corner is optional. Before I upload a photo, I must separately agree to this consent.

I expressly consent to BelieversMeet collecting, storing, reviewing and, where approved, displaying the profile photos that I choose to upload for these purposes:

- attaching my chosen photo to my Singles Corner profile;
- storing the photo in restricted-access storage;
- allowing authorised BelieversMeet moderators to review the photo for compliance with Singles Corner rules and safety requirements; and
- displaying an approved photo to the audience and under the visibility controls explained in the Singles Corner interface, once photo sharing and discovery are enabled.

I understand that:

1. I should upload only a photo that I have the right to use and that does not unlawfully expose another person''s personal information.
2. Uploaded photos may remain pending moderation until reviewed. A pending or rejected photo must not be displayed to other participants as an approved profile photo.
3. Access to photos is restricted. The current design uses a private photo-storage bucket; authorised moderators may access photos for moderation, while ordinary members must not be able to access another member''s photo merely by guessing or changing a file address.
4. This consent does not authorise facial recognition, biometric identification, unrelated image analysis, advertising use, or publication outside the Singles Corner audience described in the interface.
5. I can delete an uploaded photo. I can also withdraw this photo-processing consent. When consent is withdrawn, BelieversMeet will disable other participants'' access to my photos and provide the available owner deletion controls. A copy already downloaded or captured by another participant may not be recoverable.
6. BelieversMeet may retain a limited record of a moderation decision or security incident where reasonably necessary for safety, dispute handling or a legal obligation. The exact retention period must be stated in the final Privacy Notice.

**My affirmative choice:** By selecting **“I consent to processing my Singles Corner photos”**, I expressly consent to the photo processing described above. I understand that I can participate in Singles Corner without uploading a photo, subject to the service''s other requirements.', '33fe21c28cb44c36966ac87162cda57b8ab36c85487b32078f05b8cd21587d9f', TRUE, TRUE, TIMESTAMPTZ '2026-12-03 08:22:28.103299+00', TIMESTAMPTZ '2026-12-03 08:22:10.770019+00'),
    ('02282cd4-9e48-4a98-9e0e-a06adb0afa79'::uuid, 'terms_acceptance', '0.3-draft', 'Singles Corner Terms of Use', 'These Terms govern use of BelieversMeet Singles Corner. They apply in addition to the general BelieversMeet terms, where those general terms do not conflict with these Singles Corner-specific rules.

### 1. Eligibility and account

- You must be at least 18 years old to create or use a Singles Corner profile.
- You must use your own active BelieversMeet account. Do not impersonate another person, create a misleading identity, or share account credentials.
- You must provide accurate information and update it when it materially changes.
- BelieversMeet may restrict access where an account is inactive, blocked, suspended or otherwise ineligible under the platform rules.

### 2. Respectful conduct

You must not harass, threaten, stalk, intimidate, exploit, discriminate unlawfully against, or repeatedly contact a person who has asked you to stop. You must not send scams, fraudulent requests, unsolicited commercial promotions, unlawful content, or requests for money designed to deceive or pressure another participant.

You must not use Singles Corner to collect information about members for unrelated purposes, scrape profiles, attempt to bypass access controls, or publish another participant''s private information, messages or photos without permission.

### 3. Profile content and photos

You are responsible for the content you submit and must have the necessary rights and permissions to use it. Do not upload unlawful, abusive, deceptive, sexually exploitative or otherwise prohibited material. BelieversMeet may hold content for moderation, remove content, reject a photo, or restrict an account where reasonably necessary to enforce these Terms or protect members.

### 4. Blocking and reporting

Use the available block and report tools when you experience or observe behaviour that violates these Terms or raises a safety concern. Do not knowingly submit false or malicious reports. BelieversMeet may review relevant information and take proportionate moderation action. A report is not a guarantee of a particular outcome.

### 5. No guarantee of identity, compatibility or safety

BelieversMeet does not guarantee that another participant''s statements, identity, intentions, background, marital status, faith or conduct have been independently verified. Unless a separate verification process is expressly described, do not treat a profile as a background check. Exercise care when communicating or meeting someone, protect your financial and personal information, and seek help if you feel unsafe.

BelieversMeet does not guarantee matches, responses, relationships, marriage, compatibility or the conduct of other participants. You are responsible for your own decisions and interactions, subject to rights and protections that cannot lawfully be excluded.

### 6. Profile status and withdrawal

You may pause your profile and use the available consent controls. If a core activation consent (participation, faith-data processing, Terms or Privacy) is withdrawn, the profile is paused. A future profile-discovery consent is separate: withdrawing it disables discovery but does not by itself pause the private profile. Withdrawing the separate photo consent disables other-participant access to that user''s photos. Closing or pausing a Singles Corner profile does not necessarily delete the main BelieversMeet account or every record that BelieversMeet is legally entitled or required to retain.

### 7. Moderation and access restrictions

BelieversMeet may investigate suspected violations and may warn, restrict, suspend or remove a Singles Corner profile where reasonably necessary for safety, legal compliance or enforcement of these Terms. Where appropriate, BelieversMeet will provide a reason or a route to raise a concern, subject to privacy, safety and legal restrictions.

### 8. Changes to these Terms

BelieversMeet may update these Terms. Material changes must be brought to users'' attention. Where a change requires fresh consent or acceptance, the service must request it before relying on the changed terms.

### 9. Contact

For questions about these Terms or Singles Corner, contact **adoniakasango@gmail.com**.

**My acceptance:** By selecting **“I accept the Singles Corner Terms of Use”**, I confirm that I have read and agree to these Terms.', 'ec1699e43fac80cb7718ccd45d90989e80a73abf43ab5c6aa109db69e5091010', TRUE, TRUE, TIMESTAMPTZ '2026-12-03 08:22:28.103527+00', TIMESTAMPTZ '2026-12-03 08:22:10.770831+00'),
    ('d23134f7-1221-45c1-846d-f5f5afa9ff73'::uuid, 'privacy_notice', '0.3-draft', 'Singles Corner Privacy Notice', '**Effective date:** To be set before publication  
**Responsible organisation:** BelieversMeet (organisation name supplied; legal form, registration details and statutory address to be confirmed before publication)  
**Privacy contact:** adoniakasango@gmail.com  
**Data Protection Officer:** To be inserted if/when designated and required

### 1. Who is responsible for your information?

BelieversMeet operates Singles Corner. The owner has supplied Jinja, Uganda as the organisation''s location and confirmed that no postal address is currently available. No street/plot or other full physical address has been supplied. Before this notice is published, BelieversMeet must confirm the exact legal person or entity responsible for deciding why and how personal information is processed, its legal form and registration details, and the physical/statutory address required for the notice and PDPO registration. Jinja is recorded as a locality only; it is not represented as a postal address or assumed to satisfy statutory address requirements.

You can contact BelieversMeet about this notice or a privacy request at **adoniakasango@gmail.com**. This address is the privacy contact supplied for this draft; it is not identified as the DPO contact unless the organisation formally designates the person responsible as its Data Protection Officer.

### 2. Who may use Singles Corner?

Singles Corner is for adults aged 18 and over. BelieversMeet does not intend to create Singles Corner profiles for children. If BelieversMeet becomes aware that a child has supplied information to this feature, it will take appropriate steps to restrict the profile and handle the information in accordance with applicable law.

### 3. Information we process

Depending on the features you use and the information you choose to submit, Singles Corner may process:

- **Account and eligibility information:** your BelieversMeet account identifier and account status, information needed to check that your account is eligible, and the age-gate information or result. The final notice must state whether the system stores a full date of birth, an age value, or only an age-verification result.
- **Profile information:** your display name and the other profile details you enter into Singles Corner. The final notice must list the actual fields shown in the released form.
- **Preferences:** the preferences you choose in the Singles Corner interface. The final notice must list the actual preference fields and explain which are private and which, if any, are shared.
- **Special personal data:** the Christian faith declaration you choose to make. Information about religious beliefs is specially protected under Ugandan law. BelieversMeet will process it only for the specific purposes explained in the separate Faith Data Processing Consent.
- **Photos:** photos you choose to upload, together with associated file and moderation information. Photo uploads are optional and require separate consent.
- **Safety and moderation information:** blocks, reports, information you submit in a report, moderation decisions and resolution notes, and records needed to investigate misuse or protect members.
- **Consent records:** the consent document version, your affirmative choice, and the date/time and other evidence needed to demonstrate what you agreed to.
- **Technical and security information:** information generated by the service for authentication, access control, fraud/abuse prevention, troubleshooting and security. The final notice must identify any analytics, diagnostic or logging tools that receive personal data.

BelieversMeet must not collect more information than is necessary for the stated purposes. The final notice must be checked against the actual forms, database schema, hosting logs and enabled integrations.

### 3A. Whether information is required or optional

The final form and notice must clearly mark each field as required or optional. The current product rules and intended consequences are:

| Information or action | Required or optional | Consequence if not supplied / agreed |
|---|---|---|
| Age-gate information | Required to use Singles Corner | If you do not complete the age check or cannot establish that you are 18 or older, you cannot create or activate a Singles Corner profile. The final notice must state exactly what age data is stored. |
| Required profile fields | Required for the profile fields the form marks as mandatory | The profile cannot be completed or activated while required fields are missing. The final notice must list those fields. |
| Additional profile details and preferences | Optional wherever the form labels them optional | You may leave them blank; any related filtering or personalisation may be unavailable. The final notice must list the actual fields and effects. |
| Christian faith declaration and its separate explicit consent | Required for an active Singles Corner profile under the current product rules | You may decline, but you cannot activate an active Singles Corner profile; withdrawal of the consent pauses the profile. You may continue using other BelieversMeet features. |
| Profile discovery consent | Required only if/when you choose to enable discovery after the feature is released and the visible fields/audience are explained | Without it, your profile remains private and is not shown to other participants; profile creation and activation do not require it. |
| Profile photo consent and photo upload | Optional | You can participate without uploading a photo. If you do not consent, photo processing/upload must remain disabled. |
| Reports and blocks | Optional tools | You can use them when needed. A report may not be investigable if the information supplied is insufficient. |
| Technical/security records | Generated as part of operating and protecting the service | These records may be necessary for authentication, security and troubleshooting. The final notice must describe the actual logs and providers. |

BelieversMeet must document the lawful basis for each processing purpose rather than treating every operation as consent-based. This draft anticipates affirmative consent for the distinct consent-based purposes (including special-category faith data, profile discovery and photos), processing necessary to provide the Singles Corner service requested by the user, and processing required by law where applicable. The final bases must be confirmed against the actual processing and Ugandan law.

### 4. Why we use the information

BelieversMeet may use the information described above to:

- check adult eligibility and whether the account can participate;
- create and manage a Singles Corner profile and its status;
- process the separate consents and record consent history;
- process a Christian faith declaration for the Christian-focused service;
- store, review and, where approved, display photos according to the separate photo consent;
- provide profile discovery to eligible participants only after that feature is released and its field-level visibility controls have been explained;
- apply blocks, receive and investigate reports, moderate profiles and photos, and protect members and the service;
- maintain service security, troubleshoot faults, prevent abuse and enforce platform rules; and
- comply with legal obligations and respond to lawful requests.

BelieversMeet must not use religious-belief information or profile information for unrelated purposes that have not been explained to you and lawfully authorised.

### 5. Consent and your choices

BelieversMeet uses separate affirmative choices for participation, profile discovery, processing of Christian faith information, photo processing, and acceptance/acknowledgement of the relevant terms and privacy information.

You can decline optional photo processing and still use Singles Corner, subject to the other service requirements. A private active Singles Corner profile requires current participation, faith-data-processing, Terms and Privacy consents together with an affirmative Christian declaration. Profile-discovery consent is a separate opt-in required only before your profile is shown to other participants. You can withdraw consent through the available controls or by contacting BelieversMeet. Withdrawal of a core activation consent pauses your Singles Corner profile; withdrawal of discovery consent disables discovery without necessarily pausing the private profile. It does not automatically close your main BelieversMeet account.

Withdrawal does not invalidate processing that took place lawfully before withdrawal, and it does not prevent processing that BelieversMeet is otherwise required or permitted by law to carry out. BelieversMeet will explain any continuing retention where it cannot delete information immediately.

### 6. Who may receive your information

Depending on the feature and lawful purpose, information may be accessed by:

- authorised BelieversMeet personnel who need it to operate, support, secure or moderate Singles Corner;
- eligible signed-in Singles Corner participants, but only for profile fields and photos that have been deliberately made discoverable under the controls explained in the service, after discovery is released;
- service providers that host, operate, secure or support the platform, including the providers actually used for database, authentication, file storage, deployment, hosting, email, diagnostics or security; and
- public authorities, regulators, courts or other recipients where disclosure is required or permitted by law.

The platform currently uses Supabase for backend services and Vercel for deployment/hosting. Before this notice is published, BelieversMeet must confirm which of those providers and their subprocessors receive Singles Corner data, the relevant service locations/countries, and the applicable contracts and transfer safeguards. This draft does not assume a particular data-centre country or subprocessor list.

BelieversMeet must not sell Singles Corner profile data. Any new recipient or materially different disclosure purpose must be assessed and explained before it is enabled.

### 7. Processing or storage outside Uganda

Some platform providers may process or store information outside Uganda. BelieversMeet will identify the actual countries and providers before enabling the relevant processing and will comply with section 19 of the Data Protection and Privacy Act, 2019 and regulation 30 of the Data Protection and Privacy Regulations, 2021. This includes establishing the required level of protection or obtaining the legally required consent, demonstrating the applicable basis to the PDPO, and addressing onward transfers.

This paragraph is not itself a completed transfer assessment or a substitute for any specific consent or regulatory step that may be required. Do not publish the notice until the actual provider locations and transfer arrangements have been checked.

### 8. How long we keep information

BelieversMeet will keep personal information only for as long as necessary for the purpose for which it was collected, or as required or permitted by law. When the applicable retention period expires, information will be deleted, destroyed or de-identified as appropriate, subject to lawful exceptions and backup-system limits.

**The following retention periods must be decided and inserted before publication:**

| Information category | Retention period to be confirmed |
|---|---|
| Age-gate / age-verification information | `[Insert exact period and whether full date of birth is retained]` |
| Profile details and preferences | `[Insert period while active/paused and after closure]` |
| Uploaded photos and photo metadata | `[Insert period while uploaded, after deletion/withdrawal, and in backups]` |
| Consent history and document versions | `[Insert period and lawful reason for retaining evidence]` |
| Blocks, reports, moderation and resolution records | `[Insert period after closure/resolution]` |
| Technical, access and security logs | `[Insert period]` |
| Backups and disaster-recovery copies | `[Insert maximum backup expiry period]` |

Do not replace these placeholders with an indefinite phrase such as “as long as necessary” without adopting and documenting the actual retention schedule and giving users meaningful information about it.

### 9. How we protect information

BelieversMeet will use appropriate technical and organisational safeguards designed to prevent loss, damage, unauthorised destruction, unlawful access and unauthorised processing. Access should be limited according to role and need. Photos are designed to be stored in restricted-access storage, and profile/report data is subject to access controls.

No online system can be guaranteed completely secure. If a personal-data breach occurs, BelieversMeet will take appropriate containment and remedial steps and notify the PDPO and affected individuals as required by Ugandan law and the Regulations.

### 10. Your privacy rights

Subject to applicable law and any lawful limitations, you may:

- ask whether BelieversMeet holds personal information about you and request access to it;
- request correction of inaccurate, incomplete, misleading or outdated information;
- request deletion, destruction or blocking of information that BelieversMeet is not authorised to retain;
- object to or ask BelieversMeet to stop processing in circumstances recognised by law;
- withdraw consent for processing that relies on your consent; and
- raise a complaint with the Personal Data Protection Office.

To make a request, email **adoniakasango@gmail.com**. BelieversMeet may need to verify your identity and will respond in accordance with applicable legal requirements. Where a request cannot be fully granted, BelieversMeet will explain the reason where required.

You may also contact Uganda''s Personal Data Protection Office through **https://pdpo.go.ug/**.

### 11. Changes to this notice

BelieversMeet may update this notice when its processing changes or the law requires an update. The current version and effective date will be shown in the service. Where a change requires fresh consent, BelieversMeet will request it before carrying out the new processing.

### 12. Contact

**BelieversMeet — Privacy Contact**  
Email: **adoniakasango@gmail.com**  
Physical/postal address: `[Insert before publication]`  
Legal identity/registration details: `[Insert before publication]`  
Data Protection Officer: `[Insert name and contact if designated/required]`

**Acknowledgement:** By selecting **“I acknowledge the Singles Corner Privacy Notice”**, I confirm that I have been shown this notice and understand how BelieversMeet describes its processing of Singles Corner information. This acknowledgement does not replace any separate consent required for special personal data, photos, profile discovery or another optional processing purpose.', 'f9ca0ce0f6363d4329c5117374d4971ce9aa7db8c3d61dedcfedea1736f8c78a', TRUE, TRUE, TIMESTAMPTZ '2026-12-03 08:22:28.102147+00', TIMESTAMPTZ '2026-12-03 08:22:10.771923+00');

DO $verify$
DECLARE
    v_count integer;
    v_invalid integer;
BEGIN
    SELECT count(*)
      INTO v_count
      FROM public.singles_consent_documents
     WHERE consent_type IN (
        'singles_participation',
        'profile_discovery',
        'faith_data_processing',
        'profile_photos_processing',
        'terms_acceptance',
        'privacy_notice'
     )
       AND document_version = '0.3-draft'
       AND is_published IS TRUE
       AND is_current IS TRUE;

    SELECT count(*)
      INTO v_invalid
      FROM public.singles_consent_documents
     WHERE consent_type IN (
        'singles_participation',
        'profile_discovery',
        'faith_data_processing',
        'profile_photos_processing',
        'terms_acceptance',
        'privacy_notice'
     )
       AND document_version = '0.3-draft'
       AND (
           is_published IS DISTINCT FROM TRUE
           OR is_current IS DISTINCT FROM TRUE
           OR pg_catalog.encode(
                pg_catalog.sha256(pg_catalog.convert_to(document_body, 'UTF8')),
                'hex'
              ) IS DISTINCT FROM btrim(document_sha256::text)
       );

    IF v_count <> 6 OR v_invalid <> 0 THEN
        RAISE EXCEPTION 'Singles Corner consent seed verification failed: current/published count %, invalid content hashes/state %.',
            v_count, v_invalid;
    END IF;
END;
$verify$;

COMMIT;
