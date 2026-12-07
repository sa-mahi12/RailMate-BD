/// The course's 24 required features, written down once so the app can show
/// the teacher exactly where each one lives (R-01 … R-24).
///
/// Statuses are deliberately conservative:
/// * [RequirementStatus.inApp] - a real, reachable flow exists in this build.
/// * [RequirementStatus.repository] - satisfied by the repository rather than a
///   screen (compiled Sass, the git history, the CI pipeline); the row names
///   the exact path so it can be checked live.
/// * [RequirementStatus.substituted] - the requirement is met with an agreed
///   equivalent (e.g. OpenStreetMap for Google Maps) and is labelled as such.
/// * [RequirementStatus.outside] - the item still needs an owner action or has
///   not been announced (the TBD task).
///
/// Nothing here claims a feature the app cannot demonstrate. `whereToLook` is
/// the path the teacher should tap, and `demoKey` opens that path directly when
/// the shell can.
library;

/// How far a requirement is demonstrated by this build.
enum RequirementStatus { inApp, repository, substituted, outside }

/// One row of the course's required-features list.
class CourseRequirement {
  /// 1-based number from the handout (`R-01` … `R-24`).
  final int number;

  /// Short, human title.
  final String title;

  /// What the handout asked for, paraphrased.
  final String asked;

  /// How this build answers it, in one or two sentences.
  final String howMet;

  /// Where to tap to see it.
  final String whereToLook;

  /// Honest caveat (deviation, separate deliverable, needs a key, …).
  final String? note;

  final RequirementStatus status;

  /// Shell/demo hook, or null when there is nothing to open.
  final String? demoKey;

  const CourseRequirement({
    required this.number,
    required this.title,
    required this.asked,
    required this.howMet,
    required this.whereToLook,
    required this.status,
    this.note,
    this.demoKey,
  });

  String get id => 'R-${number.toString().padLeft(2, '0')}';
}

/// All 24 rows, in handout order.
const List<CourseRequirement> courseRequirements = <CourseRequirement>[
  CourseRequirement(
    number: 1,
    title: 'ERD deliverable',
    asked: 'Submit an ERD as a scalable PDF (Visio, EDrawMax, LaTeX, …).',
    howMet:
        'The live schema is drawn as a vector diagram: 27 tables, 2 views and '
        '45 foreign keys, generated from the catalog by '
        'scripts/generate_erd.py into a seven-page A2 PDF and shown in the app.',
    whereToLook:
        'Course requirements → ERD deliverable → Show me (Diagram or Tables).',
    status: RequirementStatus.inApp,
    demoKey: 'erd',
    note:
        'The PDF is docs/architecture/erd.pdf. The screen and the artifact are '
        'built from the same catalog snapshot, so they cannot disagree with '
        'each other; the snapshot is re-read from pg_catalog when the schema '
        'changes.',
  ),
  CourseRequirement(
    number: 2,
    title: 'Real-time comments',
    asked: 'Commenting against our own database without reloading.',
    howMet:
        'Comments are rows in Supabase and stream back over a realtime '
        'channel, so both accounts see a new comment without refreshing.',
    whereToLook: 'Journey Board → open a post → comment box.',
    status: RequirementStatus.inApp,
    demoKey: 'board',
  ),
  CourseRequirement(
    number: 3,
    title: 'Like / dislike with live counts',
    asked: 'Like/dislike buttons with a live count, like Facebook.',
    howMet:
        'One row per voter per post; the count comes from the database and '
        'updates live for every reader.',
    whereToLook: 'Journey Board → any post → thumbs up / thumbs down.',
    status: RequirementStatus.inApp,
    demoKey: 'board',
  ),
  CourseRequirement(
    number: 4,
    title: 'Real-time unique username check',
    asked: 'Username availability checked against our database, no reload.',
    howMet:
        'The sign-up form asks the usernames table as you type and shows '
        'available / taken before you submit.',
    whereToLook:
        'Bookings → Sign in → Create Account → Username field (it answers as '
        'you type).',
    status: RequirementStatus.inApp,
    demoKey: 'signup',
  ),
  CourseRequirement(
    number: 5,
    title: 'Email + phone verification',
    asked: 'Verification similar to the Gmail registration flow.',
    howMet:
        'Email uses Supabase’s emailed confirmation. Phone uses a Telegram '
        'contact-share: the bot only accepts a card the sender owns, and the '
        'app shows only a masked number.',
    whereToLook: 'Profile → Verify with Telegram → share contact in Telegram.',
    status: RequirementStatus.substituted,
    demoKey: 'profile',
    note:
        'Telegram contact-sharing replaces SMS OTP because no SMS provider '
        'account exists. Method is recorded as telegram_contact; no SMS is '
        'claimed. Teacher sign-off on the substitution is still open.',
  ),
  CourseRequirement(
    number: 6,
    title: 'Multiple fields and dropdowns',
    asked: 'Manipulate multiple text boxes and multiple dropdown lists.',
    howMet:
        'Home search is two station dropdowns plus a date picker; Passenger '
        'details adds name, mobile and email text fields and a passenger-type '
        'dropdown, all validated.',
    whereToLook: 'Search → pick a trip → select seat → Passenger details.',
    status: RequirementStatus.inApp,
    demoKey: 'search',
  ),
  CourseRequirement(
    number: 7,
    title: 'Interactive rating system',
    asked: 'Interactive real-time rating for posts or the whole app.',
    howMet:
        '1–5 stars per post, one row per user (composite primary key on post_id '
        '+ user_id, a CHECK that stars are 1–5, and RLS), average recomputed '
        'from real rows and streamed live.',
    whereToLook: 'Journey Board → open a post → stars.',
    status: RequirementStatus.inApp,
    demoKey: 'board',
  ),
  CourseRequirement(
    number: 8,
    title: 'Pagination',
    asked: 'Paginate a list instead of loading everything at once.',
    howMet:
        'The board feed loads five posts at a time and appends the next page '
        'when you tap Load more, with an explicit Retry when a page fails.',
    whereToLook: 'Journey Board → scroll to the end of the list → Load more.',
    status: RequirementStatus.inApp,
    demoKey: 'board',
  ),
  CourseRequirement(
    number: 9,
    title: 'Embedded video from an external source',
    asked:
        'Embed and play audio/video from an external database, e.g. YouTube.',
    howMet:
        'Three genuine lanes: a YouTube/Vimeo link on a board post renders a '
        'real in-app player (loaded on tap); uploaded video files play in the '
        'native player; and the station guide plays a licensed clip bundled '
        'with the app.',
    whereToLook:
        'Home → Course requirements → R-09 → Show me (opens the demo player), '
        'or Journey Board → post with a link → Play.',
    status: RequirementStatus.inApp,
    demoKey: 'video',
    note:
        'The player page is loaded with an https document origin, so the '
        'provider receives the Referer it requires. Desktop Chromium verified; '
        're-check tap-to-play on the demo phone.',
  ),
  CourseRequirement(
    number: 10,
    title: 'Maps with location data',
    asked: 'Google Maps with real-time location, or an embedded map iframe.',
    howMet:
        'The Station Guide embeds an interactive Leaflet map on '
        'OpenStreetMap tiles, with markers, popups and a station switcher.',
    whereToLook:
        'Home → Station guide → one of the eight demo stations → Open '
        'interactive guide → “Where it is”.',
    status: RequirementStatus.substituted,
    note:
        'OpenStreetMap instead of Google Maps: no billed Google key exists, '
        'and Maps JavaScript cannot be authorised from a bundled page. The map '
        'is bundled for the eight demo stations only.',
    demoKey: 'guide',
  ),
  CourseRequirement(
    number: 11,
    title: 'Session / JWT auth',
    asked: 'Use session information or JWT-based auth for login and logout.',
    howMet:
        'Supabase issues a JWT on sign-in; every request carries it, row-level '
        'security ties rows to auth.uid(), and signing out clears the session.',
    whereToLook: 'Profile → Sign in / Sign out; the session survives restarts.',
    status: RequirementStatus.inApp,
    demoKey: 'profile',
  ),
  CourseRequirement(
    number: 12,
    title: 'On-device ML (TensorFlow Lite)',
    asked: 'TensorFlow Lite (or equivalent) for real-time prediction.',
    howMet:
        'Search results are ranked by a bundled .tflite model loaded with '
        'tflite_flutter: real inference on the device, with a deterministic '
        'fallback if the model cannot load.',
    whereToLook:
        'Search → run any route → the “ML — ordered on-device…” note above '
        'the results.',
    status: RequirementStatus.inApp,
    demoKey: 'search',
  ),
  CourseRequirement(
    number: 13,
    title: 'File upload + cloud storage',
    asked: 'Image/file upload with display, stored in cloud storage.',
    howMet:
        'Photos, video and documents upload to Supabase Storage and get a row '
        'in post_attachments; a link is stored as a validated URL row and '
        'displayed back from its stored object URL or allowlisted provider.',
    whereToLook: 'Journey Board → create post → Photos / Video / File.',
    status: RequirementStatus.inApp,
    demoKey: 'board',
  ),
  CourseRequirement(
    number: 14,
    title: 'Datepicker',
    asked: 'A datepicker for choosing dates.',
    howMet:
        'Material date picker limited to the demo booking window: past days '
        'and days beyond the horizon cannot be chosen.',
    whereToLook: 'Home → the Journey date row (opens the calendar).',
    status: RequirementStatus.inApp,
    demoKey: 'search',
  ),
  CourseRequirement(
    number: 15,
    title: 'Animations (GSAP / Framer Motion)',
    asked: 'Animations embedded using GSAP or Framer Motion.',
    howMet:
        'The station guide animates with GSAP from a CDN; the Flutter app uses '
        'its own animation layer (shared durations, reduced-motion aware).',
    whereToLook:
        'Station guide → Open interactive guide → the cards animate in (needs '
        'network for the CDN).',
    status: RequirementStatus.substituted,
    note:
        'GSAP is used on the web page (the handout’s named library). Flutter '
        'cannot host GSAP/Framer; the native animation layer is documented and '
        'honours the OS "remove animations" setting.',
    demoKey: 'guide',
  ),
  CourseRequirement(
    number: 16,
    title: 'Sass or Tailwind',
    asked: 'Apply Sass or Tailwind CSS.',
    howMet:
        'Two SCSS sources are compiled with dart-sass and committed with their '
        'output: the marketing site and the station guide CSS.',
    whereToLook:
        'Repository: web-guide/guide.scss compiles to web-guide/styles.css; '
        'site/assets/styles.scss to site/assets/styles.css.',
    status: RequirementStatus.repository,
  ),
  CourseRequirement(
    number: 17,
    title: 'Modern workflow tools',
    asked: 'Git, Gulp.js, Webpack/Vite or SVN.',
    howMet:
        'Git with a single main branch, reviewed exact-path commits, and CI '
        'on every push to main; no build-tool chain is needed for Flutter.',
    whereToLook: 'GitHub repository history and Actions runs.',
    status: RequirementStatus.repository,
  ),
  CourseRequirement(
    number: 18,
    title: 'GraphQL / modern API layer',
    asked: 'GraphQL or a modern API layer such as tRPC.',
    howMet:
        'Station loading queries Supabase pg_graphql through a small GraphQL '
        'client, with a REST fallback only on transport or timeout errors.',
    whereToLook: 'Home → station picker (populated by GraphQL on launch).',
    status: RequirementStatus.inApp,
    demoKey: 'search',
  ),
  CourseRequirement(
    number: 19,
    title: 'RESTful APIs',
    asked: 'RESTful / SOAP APIs.',
    howMet:
        'Everything else (posts, comments, ratings, bookings, storage) talks '
        'to PostgREST REST endpoints with the signed-in JWT.',
    whereToLook: 'Any board action; the database rows change.',
    status: RequirementStatus.inApp,
    demoKey: 'board',
  ),
  CourseRequirement(
    number: 20,
    title: 'Report (Crystal Report)',
    asked: 'Crystal Report.',
    howMet:
        'Substituted with an in-app generated PDF: the demo e-ticket is built '
        'with the pdf package and shared through the OS share sheet (which can '
        'print it).',
    whereToLook:
        'Search → pick a trip → seat → passengers → pay (demo) → the E-Ticket '
        'screen → Download demo PDF.',
    status: RequirementStatus.substituted,
    note:
        'Crystal Reports is a Windows desktop reporting tool with no Flutter '
        'runtime. The PDF ticket is the reporting artefact; teacher sign-off on '
        'the substitution is still open.',
  ),
  CourseRequirement(
    number: 21,
    title: 'Modern frontend framework',
    asked: 'React, Next.js, Vue or Flutter for cross-platform mobile.',
    howMet: 'The whole app is Flutter (Dart), one codebase per platform.',
    whereToLook: 'Everything you see runs from lib/ in this repository.',
    status: RequirementStatus.inApp,
  ),
  CourseRequirement(
    number: 22,
    title: 'CI/CD pipeline',
    asked: 'Basic containerisation or a deployment pipeline (e.g. GitHub Actions).',
    howMet:
        'GitHub Actions runs analyse plus the full test suite and builds a '
        'debug APK on every push to main; the signed release APK/AAB is built '
        'from a manual dispatch of the release workflow.',
    whereToLook:
        'GitHub → Actions → “Flutter CI — main only” (push) and '
        '“Release — signed APKs + AAB” (dispatch).',
    status: RequirementStatus.repository,
  ),
  CourseRequirement(
    number: 23,
    title: 'Generative AI (LLM)',
    asked: 'Integrate a generative AI chat or content suggestion.',
    howMet:
        'The composer can improve a post’s wording through OpenRouter, using a '
        'key the user stores on the device; the key never reaches the server.',
    whereToLook:
        'Board → New post → write a draft → Improve wording (needs your own '
        'OpenRouter key in AI settings).',
    status: RequirementStatus.inApp,
    demoKey: 'ai',
    note:
        'Code-complete and unit-tested. Show me opens the AI key screen, which '
        'must come first; the Improve wording button itself is in Board → New '
        'post. A live model call needs a real user key; nothing here claims a '
        'response without one.',
  ),
  CourseRequirement(
    number: 24,
    title: 'Task-specific feature (TBD)',
    asked: 'Additional requirement to be announced in class.',
    howMet: 'Not announced yet, so it is not implemented.',
    whereToLook: 'Waiting on the instructor’s announcement.',
    status: RequirementStatus.outside,
    note: 'Scope is deliberately not invented.',
  ),
];

/// Rows that are fully in the app, for the summary line.
int inAppRequirementCount() => requirementCount(RequirementStatus.inApp);

/// Rows with a given status, for the summary line.
int requirementCount(RequirementStatus status) => courseRequirements
    .where((CourseRequirement r) => r.status == status)
    .length;
