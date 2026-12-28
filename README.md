# SpinOut

Error reports for [Road](https://github.com/rubyspins/spin-road) apps, on CRuby and in native binaries
compiled with [Spinel](https://github.com/matz/spinel). It sends unexpected errors to a server that
speaks Sentry's protocol, which groups them and alerts you. No dependencies.

`spin-out` is not [Spinoff](https://github.com/rubyspins/spin-off) (`spin-off`), the database gem.

```ruby
# Gemfile: gem "spin-out"
require "spin_out"

SpinOut.setup(dsn: ENV["SENTRY_DSN"], release: VERSION, root: __dir__)

class App < Road
  error do |e|
    SpinOut.capture(e, method: req.method, request_id: request_id)
    html Views.oops
  end
end

server = Road::Server.from_env(App.handler)
server.every(5) { SpinOut.deliver }
server.run
```

`capture` only writes a file. `deliver` sends it from the process Road runs jobs in, so a slow or
missing server never holds up a visitor. Without a DSN nothing happens.

Under Puma, call `SpinOut.start(every: 5)` after `setup` instead of `server.every`: it sends from a thread.

## Jobs and streams

Road's `error` block doesn't see errors in jobs, in `server.every` blocks, in a stream that has
started, or in the `error` block itself. Wrap those. The error is raised again after it is reported:

```ruby
SpinOut.watch("welcome email", except: [SpinJobs::RetryLater]) { Mailer.welcome(job) }
```

## What is sent

The exception's class, its causes, the stack inside your app, the release, environment, method, route
and request id. Never cookies, headers, parameters, bodies, the query string or the path.

- **Messages** can hold personal data, so they stay out unless you pass `messages: true` to `setup`.
- **Route:** pass the pattern, such as `route: "/posts/:id"`, never the path. Road will have it as
  `req.route_pattern` in the release after 0.16.1.
- **Files outside the app** are cut to their name.

## Options

`setup` also takes `environment:` (`"production"`), `spool:` (`"tmp/reports"`) and `root:`, the app's
directory. Give each app its own spool, on a disk that survives a deploy.

## Limits

- Five reports a minute of the same class, method and route in each process, and 100 waiting on disk.
  The rest are dropped, and the next report says how many. `SpinOut.dropped` is the count until then.
- A report is retried only when the server can't be reached or answers 429, and `Retry-After` is
  obeyed. After an hour it is dropped.

## Native builds

A default Spinel build records only the line of your own `raise`. Errors raised by Ruby itself, such as
`Integer("x")` or a method called on `nil`, have no line, so pass `route:`: those reports are grouped by
it. Building with `-g` doesn't add the missing line, and reading its frames runs `addr2line` in the request.

Not supported: tracing, breadcrumbs, user details, and crashes of the process itself. Tested with a fake
server that follows Sentry's documentation, not yet with Sentry or GlitchTip.

## Development

`bin/verify` (CRuby and Spinel) and `bin/lint`.
