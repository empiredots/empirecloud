<?php

namespace App\Http\Controllers;

use App\Models\Mailbox;
use App\Services\WebmailService;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\Gate;
use Illuminate\Validation\ValidationException;

class WebmailController extends Controller
{
    public function __construct(private WebmailService $webmail) {}

    /**
     * Open webmail for one of the signed-in account's mailboxes. The page
     * posts the ticket to the returned URL; the cookie binds it to this
     * browser. Cookies ignore ports, so Roundcube (port 443) receives a
     * binding in the POST body for webmail.<domain> (the cookie is set only when
     * webmail shares the panel hostname).
     *
     * @throws ValidationException
     */
    public function __invoke(Request $request, Mailbox $mailbox): JsonResponse
    {
        Gate::authorize('view', $mailbox);

        $session = $this->webmail->open($mailbox, $request->user());

        $response = response()
            ->json([
                'url' => $session['url'],
                'ticket' => $session['ticket'],
                'binding' => $session['binding'],
                'use_binding_field' => $session['use_binding_field'],
            ])
            ->header('Cache-Control', 'no-store');

        $legacyUrl = WebmailService::url();
        $usesLegacyHost = is_string($legacyUrl)
            && str_starts_with($session['url'], $legacyUrl);

        if ($usesLegacyHost) {
            $response = $response->withCookie(cookie(
                WebmailService::BINDING_COOKIE,
                $session['binding'],
                minutes: 2,
                path: '/webmail/',
                secure: true,
                httpOnly: true,
                sameSite: 'strict',
            ));
        }

        return $response;
    }
}
