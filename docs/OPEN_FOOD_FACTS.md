# Open Food Facts Integration Guide for GymBuddy

## 1. API Overview and Endpoints

### API Versions
- **v3 (Current)**: Latest version (v3.6 as of May 2025). Recommended for all new integrations.
  - Product read/write operations with structured data
  - Image upload via dedicated endpoints (since v3.3)
  - Attribute groups and taxonomy suggestions
  - New tags schema with tags_sources (v3.6)
  - Full-text search not available server-side; use Search-a-licious alternative

- **v2 (Deprecated)**: Older version with filter-based structured search (categories, brands, nutrients)
  - Structured search available via `/api/v2/search`

### Core Endpoints

**Production**: `https://world.openfoodfacts.org`
**Staging/Test**: `https://world.openfoodfacts.net` (requires HTTP basic auth: username "off", password "off")

#### Barcode Lookup (v3)
```
GET /api/v3/product/{barcode}.json

Example: https://world.openfoodfacts.org/api/v3/product/3274080005003.json

Response includes:
{
  "product": {
    "barcode": "3274080005003",
    "name": "Product name",
    "brands": "Brand name",
    "nutriments": {
      "energy_kcal": 150,
      "energy": 627,
      "energy_unit": "kJ",
      "proteins": 8.5,
      "carbohydrates": 20.3,
      "fat": 5.2,
      "sugars": 1.5,
      "saturated_fat": 2.1,
      "fiber": 2.0,
      "sodium": 0.5
    },
    "nutriscore_data": {
      "score": 4,
      "grade": "B",
      "saturated_fat_ratio": 20,
      "fiber_points": 5
    },
    "categories_tags": ["en:snacks"],
    "images": {...}
  }
}
```

#### Search (v3)
```
GET /api/v3/search?q={query}

Supports structured search via parameters:
- brands_tags, categories_tags, nutrient filters, allergen_tags
- Returns paginated results (default 20 per page)
```

#### Nutrition Fields Available
- **Energy**: energy (kJ), energy_kcal
- **Macros**: proteins, carbohydrates, fat, saturated_fat
- **Simple Sugars**: sugars
- **Other**: sodium, salt, fiber, alcohol
- **Per Serving vs Per 100g**: Most values available in both forms

---

## 2. API Rules and Requirements

### User-Agent (Required)
All requests must include a custom User-Agent in the format:
```
AppName/Version (ContactEmail)
Example: GymBuddy/1.0 (contact@example.com)
```
Failure to provide a proper User-Agent may result in your requests being flagged as bot traffic.

### Authentication
- **Read Operations**: Only require the custom User-Agent (no credentials needed)
- **Write Operations** (POST/PUT/DELETE): Require account credentials via:
  - Session cookies (preferred, max 10 per user) or
  - user_id and password parameters in request body

**Important**: Production and staging have separate databases. Accounts don't transfer; create test accounts on staging separately.

### Rate Limits
- **Product read queries**: 15 requests/min per IP address
- **Search queries**: 10 requests/min per IP address
- **Consequence**: IP bans if limits exceeded (recoverable via email request)
- **Per-user limits apply** when requests originate from end-users (e.g., direct from mobile app)

### Licensing (ODbL)
- Database licensed under **Open Database License (ODbL)**
- **Requirements**:
  - Attribution: Credit Open Food Facts in your app
  - Share-alike: If combining with other data, resulting DB must be released as open data
- **Images**: Creative Commons Attribution ShareAlike
- **Data Disclaimer**: "Data is provided voluntarily by users. No assurances of accuracy, completeness, or reliability."

---

## 3. Bulk Data and Offline Options

### Download Complete Database
- **URL**: https://world.openfoodfacts.org/data
- **Formats**: MongoDB dump, JSONL (each line is a record), CSV (via advanced search)
- **Frequency**: Nightly updates
- **Size**: Several GB (requires significant storage)
- **Limitations**: CSV export limited to 10,000 results; use JSONL or MongoDB dump for complete data

### Practical Offline Strategy
For a gym app (typically 5,000-50,000 common products in user's market):
1. Download JSONL or CSV subset of popular products (brands, categories relevant to your market)
2. Import into SQLite on phone during initial app setup
3. Periodically sync with server cache (weekly/monthly)
4. Use API for barcode lookups if product not in local DB (fallback to online)

---

## 4. Official Dart/Flutter Package (openfoodfacts)

### Package Details
- **Latest version**: 3.29.0 (December 2025)
- **Repository**: https://github.com/openfoodfacts/openfoodfacts-dart
- **Pub.dev**: https://pub.dev/packages/openfoodfacts
- **Actively maintained**: Regular updates including barcode encoding, nutrient support, GS1 Sunrise 2027 compatibility

### Pros
- **Abstraction**: Handles User-Agent, serialization, API versioning
- **Object Models**: Pre-built Product, Nutriment classes
- **Write Support**: Full CRUD operations with built-in account management
- **Well-documented**: Used by Smooth App (official OFF mobile app)
- **Barcode Methods**: Utility functions for barcode encoding/validation

### Cons
- **Dependency Overhead**: ~100KB added to app binary
- **Tied to OFF Versioning**: Breaking changes with API upgrades (e.g., v3.6 tags schema change)
- **Limited Customization**: Harder to optimize for offline scenarios
- **Learning Curve**: API surface is large; requires study of object models

### Recommendation
**Use the package for**: Production apps with server infrastructure and reliable internet.
**Use plain http calls for**: Offline-first mobile apps with aggressive caching where you control serialization.

---

## 5. Recommended GymBuddy Integration Design

### Architecture Decision: Phone Calls Direct vs Server Proxy

**Recommended: Hybrid Approach**
- **Barcode Scan**: Direct call from phone to Open Food Facts (faster, no laptop dependency)
- **Search/Browse**: Via server proxy with caching layer (reduce API quota usage)
- **Sync Strategy**: Server caches popular products; phone syncs daily

**Rationale**:
- Barcode lookups are high-latency-sensitive; direct calls better UX
- Search is lower frequency; server cache reduces rate limit pressure
- Phone offline mode: serve from SQLite without any network

### SQLite Schema (food_log table)
```sql
CREATE TABLE food_log (
  id TEXT PRIMARY KEY,
  user_id TEXT NOT NULL,
  barcode TEXT,
  product_name TEXT NOT NULL,
  brand TEXT,
  serving_size_g REAL,
  
  -- Nutrition per serving (actual consumed amount)
  energy_kcal REAL,
  protein_g REAL,
  carbs_g REAL,
  fat_g REAL,
  sugar_g REAL,
  
  -- Metadata
  quantity_consumed REAL,  -- e.g., 150 (grams) or 1 (serving)
  unit TEXT,  -- "g", "serving", "ml"
  timestamp DATETIME,
  nutriscore_grade TEXT,
  data_quality INTEGER,  -- 0=low, 1=medium, 2=high (confidence in OFF data)
  
  -- Sync flags
  synced INTEGER DEFAULT 0,
  last_updated DATETIME,
  
  FOREIGN KEY(user_id) REFERENCES users(id)
);

CREATE TABLE food_cache (
  barcode TEXT PRIMARY KEY,
  product_data TEXT,  -- JSON from OFF
  last_fetched DATETIME,
  ttl_hours INTEGER DEFAULT 168  -- 1 week cache
);
```

### Barcode Scanning Package
**Recommended**: `mobile_scanner` (v7.4.0+)
- **Pros**: Fast, lightweight, real-time detection, maintained
- **Platform Support**: 
  - Android: CameraX + bundled MLKit (3-10MB increase) or unbundled via Play Services (600KB)
  - iOS: AVFoundation + Apple Vision
  - Web: ZXing
- **Alternative**: `mlkit_scanner` if you need only barcode (not QR)

### Offline Behavior
1. **On First Launch**: Download subset of ~5,000 popular products (filtered by user's market/language)
2. **On Barcode Scan**:
   - Check local cache first (SQLite food_cache table)
   - If miss and online: fetch from OFF, cache, display
   - If miss and offline: show "Product not in offline database" prompt
3. **Weekly Sync**: Check for updated nutrition data on popular products in user's log

### Data Quality Caveats
- **Nutrition Missing**: ~30-40% of products lack complete nutrition data
- **Incorrect Values**: User-submitted; no verification. Flag `data_quality` field
- **Allergen Data**: Often incomplete; don't rely for allergy-critical apps
- **Serving Size Ambiguity**: Many products use "per 100g" only; provide UI to specify quantity consumed
- **Localization**: Product info may not be in user's language (check language tags in response)

---

## 6. Phased Integration Plan with Effort Estimates

### Phase 1: Proof of Concept (1-2 weeks)
**Goal**: Barcode scan → fetch nutrition from OFF, display in app

**Tasks**:
1. Add `mobile_scanner` to pubspec.yaml (~2h)
2. Implement barcode scan UI (permission handling, camera feed) (~6h)
3. Add http client with User-Agent header (~2h)
4. Parse barcode lookup response, extract key nutrients (~4h)
5. Display nutrition info in UI (~4h)
6. Manual testing against production API (~2h)

**Effort**: ~20h | **Endpoint**: `GET /api/v3/product/{barcode}.json`

### Phase 2: Offline Caching (2-3 weeks)
**Goal**: Cache nutrition data in SQLite; work offline for previously scanned products

**Tasks**:
1. Design food_log + food_cache schema (~3h)
2. Create database migration system (~4h)
3. Implement cache check → lookup flow (~6h)
4. Add data quality confidence field (~2h)
5. UI to show "offline" vs "live" data badge (~3h)
6. Manual testing: disable internet, verify cached behavior (~2h)

**Effort**: ~20h | **Dependency**: Phase 1 complete

### Phase 3: Server Integration (2-3 weeks)
**Goal**: Add server proxy layer; sync popular products; reduce API quota

**Tasks**:
1. FastAPI endpoint for barcode lookup proxy (rate limit + cache) (~6h)
2. FastAPI endpoint for product search proxy (~6h)
3. Implement daily sync of top products (weighted by user frequency) (~8h)
4. Add conflict resolution if server and phone caches diverge (~4h)
5. Integration tests (mock OFF API) (~4h)

**Effort**: ~28h | **Dependency**: Phase 2 complete | **Requires**: Laptop server running

### Phase 4: Advanced Features (3-4 weeks)
**Goal**: Nutrition tracking dashboard, macro goals, offline search

**Tasks**:
1. Add nutriscore display + health score badges (~4h)
2. Daily nutrition aggregation (total kcal, protein, etc.) (~6h)
3. Macro goals UI + visual progress bars (~6h)
4. Offline text search via local index (SQLite FTS) (~8h)
5. Export food log (CSV/PDF) (~4h)
6. Analytics: top foods, nutrient trends (~4h)

**Effort**: ~32h | **Dependency**: Phase 3 complete

### **Total Effort**: ~100-110 hours (~2.5-3 person-weeks for experienced Flutter dev)

---

## 7. Source URLs

- Open Food Facts API docs: https://openfoodfacts.github.io/openfoodfacts-server/api/
- OpenAPI spec (v3): https://world.openfoodfacts.org/files/redocly/api-v3.redoc-static.html
- Dart package: https://pub.dev/packages/openfoodfacts
- Licensing guide: https://openfoodfacts.github.io/documentation/docs/Product-Opener/api/tutorials/license-be-on-the-legal-side/
- Bulk data download: https://world.openfoodfacts.org/data
- mobile_scanner package: https://pub.dev/packages/mobile_scanner
- Rate limits & rules: https://support.openfoodfacts.org/help/en-gb/12-api-data-reuse/94-are-there-conditions-to-use-the-api

---

## Key Takeaways

1. **API v3.6 is current** but under active development; expect occasional breaking changes.
2. **Rate limits are per-IP (production) and per-user (mobile)**; design for caching + server proxy to avoid quota exhaustion.
3. **Offline-first is achievable**: Download ~5K products on install, cache barcode lookups, sync weekly.
4. **Dart package is robust** but adds overhead; plain http is leaner for offline-first apps.
5. **Data quality varies**: 30-40% products lack nutrition; implement confidence flags and user feedback.
6. **ODbL requires attribution**: Display "Powered by Open Food Facts" in app; share-alike clause applies if you resell data.
7. **Staging at https://world.openfoodfacts.net** (basic auth "off"/"off"); production at https://world.openfoodfacts.org.

---

## Recommended Design for GymBuddy

**Three-Tier Hybrid Approach**:

| Layer | Component | Details |
|-------|-----------|---------|
| **Tier 1: Device** | SQLite cache + local search | 5K products, weekly sync, 100% offline support |
| **Tier 2: Barcode Scan** | Direct OFF API (no server) | Real-time, ~200ms latency, respects rate limits |
| **Tier 3: Server Proxy** | FastAPI cache layer (laptop) | Caches search results, syncs popular products, reduces quota |

**Offline Behavior**: Barcode not in cache → show "offline mode; try sync"

**Effort Timeline**: 100-110 hours (4 phases over ~3 months at part-time pace)

**Next Step**: Phase 1 (proof of concept barcode scan) takes ~20 hours and validates feasibility.
