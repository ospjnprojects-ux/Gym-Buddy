//! gb-products: products (+ GS1 fallback), food reference and food review (SPEC 9). Port of products.py,
//! product_rules.py, food_ref.py, food_rules.py, food_review.py.
//!
//! Route precedence follows FastAPI declaration order (SPEC 2): a static sibling of a `{param}` route also answers
//! the methods of the param route as if the static segment were the parameter (`GET /api/products/status` ->
//! 400 barcode error, `GET /admin/ingredients/import` -> 404 ingredient not found, ...). axum would otherwise
//! answer 405 for those.
#![forbid(unsafe_code)]
// gb_core::error::ApiError is large by design (core's type, used by every handler); boxing it is a core decision.
#![allow(clippy::result_large_err)]
use gb_core::prelude::*;

pub mod common;
pub mod food_ref;
pub mod food_review;
pub mod products;
pub mod rules;

use food_ref::Kind;

type RawQ = axum::extract::Query<std::collections::HashMap<String, String>>;

/// Phone routes: /api/products*, /api/nutrients, /api/ingredients, /api/dishes_ref, /api/food/review.
pub fn router() -> Router<AppState> {
    async fn get_as(st: AppState, name: &'static str) -> ApiResult<Json<Value>> {
        products::get_product_inner(st, name.to_string()).await
    }
    Router::new()
        .route("/api/products", post(products::post_product))
        .route(
            "/api/products/status",
            post(products::status)
                .get(|State(st): State<AppState>, _u: SyncUser| get_as(st, "status")),
        )
        .route(
            "/api/products/seen",
            post(products::seen).get(|State(st): State<AppState>, _u: SyncUser| get_as(st, "seen")),
        )
        .route("/api/products/:barcode", get(products::get_product))
        .route(
            "/api/products/:barcode/photo/:role",
            get(products::get_photo).put(products::put_photo),
        )
        .route("/api/nutrients", get(food_ref::get_nutrients))
        .route("/api/ingredients", get(food_ref::get_ingredients))
        .route("/api/dishes_ref", get(food_ref::get_dishes))
        .route("/api/food/review", post(food_review::post_review))
}

/// GET/PUT/DELETE of `/admin/<kind>/{id}` answered for a static sibling segment `name`.
/// `with_get` = false when the static route has its own GET.
fn ref_id_methods(
    kind: Kind,
    name: &'static str,
    with_get: bool,
) -> axum::routing::MethodRouter<AppState> {
    let m = axum::routing::put(move |State(st): State<AppState>, body: axum::body::Bytes| {
        food_ref::edit(st, kind, name.to_string(), body)
    })
    .delete(move |State(st): State<AppState>, q: RawQ| {
        food_ref::delete_row(st, kind, name.to_string(), q)
    });
    if with_get {
        m.get(move |State(st): State<AppState>| food_ref::get_one(st, kind, name.to_string()))
    } else {
        m
    }
}

/// Admin routes (full paths): /admin/products*, /admin/ingredients*, /admin/dishes_ref*, /admin/food/review.
pub fn admin_router() -> Router<AppState> {
    Router::new()
        // products
        .route("/admin/products", get(products::admin_search))
        .route(
            "/admin/products/stats",
            get(products::admin_stats)
                .put(|State(st): State<AppState>, body: axum::body::Bytes| {
                    products::admin_edit_inner(st, "stats".into(), body)
                })
                .delete(|State(st): State<AppState>| {
                    products::admin_delete_inner(st, "stats".into())
                }),
        )
        .route(
            "/admin/products/:barcode",
            get(products::admin_get)
                .put(products::admin_edit)
                .delete(products::admin_delete),
        )
        .route(
            "/admin/products/:barcode/photo/:role",
            get(products::admin_get_photo)
                .put(products::admin_put_photo)
                .delete(products::admin_delete_photo),
        )
        // ingredients: import and stats are declared before {rid}
        .route(
            "/admin/ingredients/import",
            ref_id_methods(Kind::Ingredients, "import", true).post(food_ref::import_ingredients),
        )
        .route(
            "/admin/ingredients/stats",
            ref_id_methods(Kind::Ingredients, "stats", false).get(food_ref::ingredient_stats),
        )
        .route("/admin/ingredients", get(food_ref::list_ingredients))
        .route(
            "/admin/ingredients/:rid",
            get(food_ref::get_ingredient)
                .put(food_ref::edit_ingredient)
                .delete(food_ref::delete_ingredient),
        )
        // dishes
        .route(
            "/admin/dishes_ref/import",
            ref_id_methods(Kind::Dishes, "import", true).post(food_ref::import_dishes),
        )
        .route("/admin/dishes_ref", get(food_ref::list_dishes))
        .route(
            "/admin/dishes_ref/:rid",
            get(food_ref::get_dish)
                .put(food_ref::edit_dish)
                .delete(food_ref::delete_dish),
        )
        // food review
        .route("/admin/food/review", get(food_review::admin_review))
}
