Here's a small rate limiter you can drop into the bridge. It's a **token bucket**: each caller gets a few requests at once, and they refill over time.

### How it works

1. Every caller has a bucket with a maximum size.
2. Each request takes one token; an empty bucket means *wait*.
3. Tokens come back at a steady rate, so $t = \frac{n}{r}$ seconds refill $n$ of them.

```js
// One bucket per caller, refilled as time passes.
class RateLimiter {
  constructor({ size = 20, perSecond = 5 } = {}) {
    this.size = size;
    this.perSecond = perSecond;
    this.buckets = new Map();
  }
  take(key, now = Date.now()) {
    const b = this.buckets.get(key) ?? { left: this.size, at: now };
    b.left = Math.min(this.size, b.left + ((now - b.at) / 1000) * this.perSecond);
    b.at = now;
    this.buckets.set(key, b);
    if (b.left < 1) return false;
    b.left -= 1;
    return true;
  }
}
```

| Setting | Default | What it does |
| --- | --- | --- |
| `size` | 20 | Requests allowed in a burst |
| `perSecond` | 5 | How fast they come back |

So over a day a caller gets at most

$$N = s + \int_0^{86400} r \, dt = s + 86400\,r$$

requests, with $s$ the `size`.

> Keep the map small: drop buckets that have been full for an hour.

Then check it before each request, for example `if (!limiter.take(user.id)) return tooMany(res)`. Want me to add it to the server?
