<?php

namespace App\Console\Commands;

use App\Models\User;
use App\Services\AuditLogger;
use App\Support\GeneratedPassword;
use Illuminate\Console\Command;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Validator;
use Illuminate\Validation\Rules\Password;
use Symfony\Component\Console\Output\OutputInterface;

class ResetPasswordCommand extends Command
{
    /**
     * @var string
     */
    protected $signature = 'empirehost:reset-password
        {username : Account whose password to reset}
        {--password= : New password; one is generated when omitted}';

    /**
     * @var string
     */
    protected $description = 'Reset an account password from the server, e.g. a lost admin password';

    public function handle(AuditLogger $audit): int
    {
        $user = User::query()->where('username', (string) $this->argument('username'))->first();

        if ($user === null) {
            $this->components->error("No account named [{$this->argument('username')}].");

            return self::FAILURE;
        }

        $generated = $this->option('password') === null;
        $password = $generated ? GeneratedPassword::make() : (string) $this->option('password');

        // A generated password has no symbols, which the policy asks of
        // passwords people choose; it is random instead.
        $validator = Validator::make(['password' => $password], [
            'password' => ['required', 'string', ...($generated ? [] : [Password::default()])],
        ]);

        if ($validator->fails()) {
            foreach ($validator->errors()->all() as $error) {
                $this->components->error($error);
            }

            return self::FAILURE;
        }

        DB::transaction(function () use ($user, $password, $audit): void {
            $user->forceFill(['password' => $password])->save();

            // Sign the account out everywhere: whoever had the old password
            // must not keep a session or a "remember me" cookie.
            $user->endSessions();

            $audit->record('account.password_reset', $user, ['via' => 'cli']);
        });

        $this->components->info("Password for [{$user->username}] reset; existing sessions were signed out.");

        if ($generated) {
            // The password gets a line of its own, exactly as it is: a console
            // component adds a full stop to a message that does not end in one,
            // and after a password that full stop looks like part of it. Raw,
            // so the console never reads "<" or "\" in it as formatting.
            $this->components->warn('New password (shown only once):');
            $this->output->writeln($password, OutputInterface::OUTPUT_RAW);
        }

        return self::SUCCESS;
    }
}
