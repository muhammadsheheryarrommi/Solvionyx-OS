// ---------------------------------------------------------------------------
// Solvionyx OS token API (v1)
//
// WHY A NEW PREFIX INSTEAD OF REUSING /api/drive/listing
//
// routes/web.php already registers those URIs, under the `web` middleware and
// the SESSION guard -- its own comment says so: "Drive SPA API
// (session-authenticated)". They exist for the Cloud web app's JavaScript,
// which authenticates by cookie on the same origin.
//
// Registering the same method+URI here would not add an alternative: Laravel
// matches the FIRST registered route, api.php is loaded before web.php, and
// the SPA's own cookie-authenticated requests would start hitting a
// sanctum-guarded route and get 401. That would break the Cloud website to
// fix the OS. So these live under /api/v1/ and collide with nothing.
//
// The controllers are reused UNCHANGED and need no changes: they read
// $request->user(), which Sanctum populates exactly as the session guard
// does, and they touch no session or cookie state (verified by grep across
// DriveController, FileController and FolderController -- zero matches for
// session(, Session:: or cookie(). resolveWorkspace() reads only
// $request->query('workspace_id') and the user's own workspaces).
//
// No route names are declared. The names in web.php (api.drive.listing, ...)
// are already taken and must stay pointing at the SPA routes.
Route::prefix('v1')->group(function () {

    Route::get('drive/listing', [\App\Http\Controllers\DriveController::class, 'listing']);
    Route::get('drive/search', [\App\Http\Controllers\DriveController::class, 'search']);

    Route::prefix('files')->controller(\App\Http\Controllers\FileController::class)->group(function () {
        Route::get('{uuid}', 'show');
        Route::get('{uuid}/preview', 'preview');
        Route::patch('{uuid}/rename', 'rename');
        Route::patch('{uuid}/move', 'move');
        Route::post('{uuid}/star', 'star');
        Route::post('{uuid}/restore', 'restore');
        Route::delete('{uuid}', 'destroy');
    });

    Route::prefix('folders')->controller(\App\Http\Controllers\FolderController::class)->group(function () {
        Route::post('/', 'store');
        Route::get('{uuid}', 'show');
        Route::patch('{uuid}/rename', 'rename');
        Route::patch('{uuid}/move', 'move');
        Route::post('{uuid}/star', 'star');
        Route::delete('{uuid}', 'destroy');
    });

    Route::post('uploads/chunk', [\App\Http\Controllers\UploadController::class, 'chunk']);
    Route::post('uploads/finalize', [\App\Http\Controllers\UploadController::class, 'finalize']);
});
