<?php

use App\Services\ServerSettingsService;
use Illuminate\Database\Migrations\Migration;
use Illuminate\Support\Facades\DB;

return new class extends Migration
{
    public function up(): void
    {
        DB::table('users')->where('locale', 'id')->update(['locale' => null]);

        DB::table('settings')
            ->where('key', ServerSettingsService::DEFAULT_LOCALE)
            ->where('value', 'id')
            ->update(['value' => 'en']);
    }

    public function down(): void
    {
        //
    }
};
