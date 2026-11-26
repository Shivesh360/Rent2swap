# Rent2Swap – AI-Powered Campus Student Marketplace

**Rent2Swap** is a full-stack campus marketplace built for college students to **Rent**, **Sell**, and **Swap (Exchange)** academic and hostel essentials — including textbooks, calculators, laptops, cameras, cycles, musical instruments, lab gear, and electronics — within a verified student community.

---

## Key Features

- **Verified Student Community:** Email/password registration with salted Werkzeug password hashing (`scrypt`/`PBKDF2`), security-question account recovery, and College ID (front + back image/PDF) verification reviewed by administrators.
- **Rent, Sell & Swap Workflows:** Full multi-stage transaction lifecycle (`Pending` → `Accepted` → `Return Requested` / `Completed` / `Cancelled` / `Rejected`) with audit history, mutual confirmations, peer reviews, and damage/issue reporting.
- **Multi-Image Listings:** Up to 8 server-validated images (JPG, PNG, WEBP via Pillow binary verification) per listing, uploaded concurrently to **Supabase Storage**.
- **AI-Powered Campus Intelligence (Gemini API):**
  - **AI Smart Search (`/ai-search`):** Natural-language query parsing (category, transaction type, budget, keywords) backed by real-time PostgreSQL results with automatic local keyword fallback if Gemini is unreachable.
  - **AI Smart Matching (`/ai-matching`):** Automated mutual swap/exchange matching across active campus listings.
  - **AI Recommendations (`/ai-recommendations`):** Personalized campus item recommendations from live database inventory.
- **Private Messaging (`/inbox`, `/messages`):** Listing-linked 1-on-1 student conversations with unread counts and polling REST endpoints.
- **Admin Control Center (`/admin`):** Role-based admin portal for reviewing student verification documents via short-lived server-generated signed URLs, moderating listings, managing students, resolving damage/abuse reports, and auditing admin actions.
- **Security Hardening:** CSRF protection (`Flask-WTF`), parameterized SQL queries, private server-side cloud storage for sensitive ID/damage files (`Cache-Control: private, no-store`), session version invalidation on password reset, and production fail-fast checks for `SECRET_KEY` and database credentials.

---

## Technology Stack

| Layer | Technology |
| :--- | :--- |
| **Frontend** | HTML5, CSS3, Bootstrap 5.3, Bootstrap Icons, Vanilla JavaScript, Three.js (`r128` CDN for Aurora background), HTML5 Canvas (`floating-threads.js`) |
| **Backend** | Python 3.11+, Flask 3, Flask-WTF (CSRF), Werkzeug Security, Pillow, Gunicorn |
| **Database** | Supabase PostgreSQL (`psycopg2-binary`) |
| **Object Storage** | Supabase Storage (`listings` public bucket; `verifications` & `damage_reports` private buckets with backend signed URLs) |
| **AI Integration** | Google Gemini API (server-side REST via `gemini_service.py`, API key never exposed to browser) |
| **Deployment** | Render (`Procfile` with Gunicorn WSGI server) |

---

## Project Structure

```text
Rent2swap/
├── app.py                        # Main Flask application, routes, auth, storage & DB layer (WSGI: app:app)
├── config.py                     # Environment-driven configuration & production security hardening
├── gemini_service.py             # Server-side Gemini AI search, matching & fallback parser
├── requirements.txt              # Python production dependencies
├── Procfile                      # Render / Gunicorn start command
├── .env.example                  # Template of required environment variables (placeholders only)
├── .gitignore                    # Excludes .env*, static/uploads/, local DBs, caches & backups
├── database/
│   └── schema.sql                # Reference SQL schema
├── templates/                    # Jinja2 HTML templates
│   ├── base.html                 # Shared layout, navbar, alerts, Three.js & Bootstrap 5
│   ├── index.html                # Landing page
│   ├── marketplace.html          # Searchable/filterable catalog
│   ├── item_details.html         # Listing details, gallery & Rent/Sell/Swap request forms
│   ├── add_listing.html          # Multi-image listing creation form
│   ├── edit_listing.html         # Listing editing form
│   ├── dashboard.html            # Student dashboard
│   ├── my_listings.html          # Manage owned listings
│   ├── requests.html             # Incoming/outgoing Rent, Sell & Swap tracker
│   ├── messages.html             # Private messaging inbox
│   ├── verification.html         # College ID verification submission
│   ├── ai_search.html            # Gemini AI Smart Search UI
│   ├── ai_matching.html          # AI Swap Matching UI
│   ├── ai_recommendations.html   # AI Recommendations UI
│   ├── login.html / register.html / forgot_password.html / profile.html
│   └── admin/                    # Admin Control Center templates
└── static/
    ├── css/                      # style.css, rent2swap-theme.css
    ├── js/                       # aurora-wave.js, floating-threads.js, multi-image-uploader.js, script.js, search-bar.js
    └── images/placeholders/      # Category fallback SVG icons
```

---

## Local Development Setup

### 1. Prerequisites
- Python 3.10+
- A [Supabase](https://supabase.com/) project with:
  - PostgreSQL database enabled
  - Storage buckets created: `listings` (public), `verifications` (private), and `damage_reports` (private)
- A [Google Gemini API key](https://aistudio.google.com/apikey) (optional for basic catalog browsing; required for AI-powered parsing)

### 2. Install Dependencies
```bash
python3 -m venv .venv
source .venv/bin/activate        # On Windows: .venv\Scripts\activate
pip install -r requirements.txt
```

### 3. Configure Environment Variables
Copy `.env.example` to `.env` and fill in your credentials (never commit `.env`):
```bash
cp .env.example .env
```

Required variables:
```env
SECRET_KEY=<random-64-char-hex-string>
FLASK_ENV=development
USE_POSTGRES=true
SUPABASE_PROJECT_ID=<your-supabase-project-id>
SUPABASE_URL=https://<your-supabase-project-id>.supabase.co
DATABASE_URL=postgresql://postgres:<password>@db.<your-supabase-project-id>.supabase.co:5432/postgres
SUPABASE_API_KEY=<your-supabase-anon-or-publishable-key>
SUPABASE_SERVICE_ROLE_KEY=<your-supabase-service-role-key>
GEMINI_API_KEY=<your-gemini-api-key>
```

### 4. Run Locally
```bash
gunicorn app:app --bind 0.0.0.0:3000 --workers 1 --threads 4 --timeout 120
```
Open `http://127.0.0.1:3000` in your browser. Health check is available at `GET /health`.

---

## Deploying to Render

1. Create a new **Web Service** on [Render](https://render.com/) connected to this GitHub repository.
2. Select **Python 3** as the runtime environment:
   - **Build Command:** `pip install -r requirements.txt`
   - **Start Command:** `gunicorn app:app --bind 0.0.0.0:$PORT --workers 2 --threads 4 --timeout 120` *(matches `Procfile`)*
   - **Health Check Path:** `/health`
3. Add the following **Environment Variables** in the Render dashboard:
   - `SECRET_KEY` — generate with `python3 -c "import secrets; print(secrets.token_hex(32))"`
   - `FLASK_ENV=production`
   - `USE_POSTGRES=true`
   - `SUPABASE_PROJECT_ID`
   - `SUPABASE_URL`
   - `DATABASE_URL` *(or `DB_HOST`, `DB_PORT`, `DB_USER`, `DB_PASSWORD`, `DB_NAME`)*
   - `SUPABASE_API_KEY`
   - `SUPABASE_SERVICE_ROLE_KEY` *(server-side only — required for persistent Supabase Storage uploads and admin signed URLs)*
   - `GEMINI_API_KEY` *(server-side only)*
   - `SESSION_COOKIE_SECURE=true`
   - `SESSION_COOKIE_SAMESITE=Lax`
   - `ALLOW_IFRAME_EMBED=false`
   - `ENABLE_DEMO_SEED=false`
4. Deploy and verify `GET /health` returns `{"status": "ok"}`.

---

## Security Notes

- `.env`, `static/uploads/`, local databases (`*.db`, `*.sqlite*`), and virtual environments are excluded from Git via `.gitignore`.
- `SUPABASE_SERVICE_ROLE_KEY` and `GEMINI_API_KEY` are read strictly on the backend and never sent to browser templates or JavaScript.
- Sensitive student ID verification documents (`verifications/`) and damage photos (`damage_reports/`) are persisted exclusively in private Supabase Storage buckets and served only to authorized owners/admins.
