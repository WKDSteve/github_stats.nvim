---@module 'github_stats.@types.gh_api'

---@class GHStats.GithubApiClone
---@field timestamp string ISO 8601 timestamp
---@field count integer Total clones
---@field uniques integer Unique cloners

---@class GHStats.GithubApiClonesResponse
---@field count integer Total clones over period
---@field uniques integer Total unique cloners
---@field clones GHStats.GithubApiClone[] Daily breakdown

---@class GHStats.GithubApiView
---@field timestamp string ISO 8601 timestamp
---@field count integer Total views
---@field uniques integer Unique visitors

---@class GHStats.GithubApiViewsResponse
---@field count integer Total views over period
---@field uniques integer Total unique visitors
---@field views GHStats.GithubApiView[] Daily breakdown

---@class GHStats.GithubApiReferrer
---@field referrer string Referrer domain/path
---@field count integer Number of referrals
---@field uniques integer Unique referrers
---@field is_new boolean|nil First seen within the last 7 days (set by analytics, never by GitHub)

---@class GHStats.GithubApiPath
---@field path string Repository path
---@field title string Page title
---@field count integer Number of views
---@field uniques integer Unique visitors
---@field is_new boolean|nil First seen within the last 7 days (set by analytics, never by GitHub)

---What the server answered to one request, beside the data or the error text.
---@class GHStats.ApiAnswer
---@field status? integer HTTP status; nil without a response (no network, a timeout, no curl)
---@field rate_limited? boolean A 429, or a 403 whose headers say that the rate limit is the reason

---A repository GitHub says is public.
---@class GHStats.FoundRepo
---@field name string "owner/name"
---@field id integer|nil GitHub's id, which a rename does not change
---@field fork boolean
---@field archived boolean
---@field stars integer|nil

---@class GHStats.StoredMetricData
---@field timestamp string When data was fetched
---@field data GHStats.GithubApiClonesResponse|GHStats.GithubApiViewsResponse|GHStats.GithubApiReferrer[]|GHStats.GithubApiPath[] Raw API response

return {}
