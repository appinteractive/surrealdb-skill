-- =============================================================================
-- Social Network Schema — Complete SurrealDB Example
-- Demonstrates: tables, fields, relations, indexes, events, permissions,
--               computed views, graph queries, and record ID patterns.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. Authentication
-- ---------------------------------------------------------------------------

DEFINE ACCESS user_access ON DATABASE TYPE RECORD
    SIGNUP (
        CREATE user SET
            email = $email,
            username = $username,
            pass = crypto::argon2::generate($pass),
            display_name = $username,
            created_at = time::now()
    )
    SIGNIN (
        SELECT * FROM user
        WHERE email = $email
        AND crypto::argon2::compare(pass, $pass)
    )
    DURATION FOR TOKEN 15m, FOR SESSION 24h;

-- ---------------------------------------------------------------------------
-- 2. Tables and Fields
-- ---------------------------------------------------------------------------

-- Users
DEFINE TABLE user SCHEMAFULL
    PERMISSIONS
        FOR select FULL
        FOR create NONE                              -- signup only via access
        FOR update WHERE id = $auth.id
        FOR delete WHERE id = $auth.id;

DEFINE FIELD email        ON TABLE user TYPE string ASSERT string::is_email($value);
DEFINE FIELD username     ON TABLE user TYPE string ASSERT string::len($value) >= 3;
DEFINE FIELD pass         ON TABLE user TYPE string PERMISSIONS FOR select NONE;  -- never expose
DEFINE FIELD display_name ON TABLE user TYPE string;
DEFINE FIELD bio          ON TABLE user TYPE option<string>;
DEFINE FIELD avatar_url   ON TABLE user TYPE option<string>;
DEFINE FIELD role         ON TABLE user TYPE "user" | "moderator" | "admin" DEFAULT "user";
DEFINE FIELD created_at   ON TABLE user TYPE datetime DEFAULT time::now() READONLY;
DEFINE FIELD updated_at   ON TABLE user TYPE datetime VALUE time::now();

DEFINE INDEX idx_user_email    ON TABLE user FIELDS email UNIQUE;
DEFINE INDEX idx_user_username ON TABLE user FIELDS username UNIQUE;

-- Posts
DEFINE TABLE post SCHEMAFULL
    PERMISSIONS
        FOR select WHERE published = true OR author = $auth.id
        FOR create WHERE $auth.id IS NOT NONE
        FOR update WHERE author = $auth.id
        FOR delete WHERE author = $auth.id OR $auth.role IN ["moderator", "admin"];

DEFINE FIELD title      ON TABLE post TYPE string;
DEFINE FIELD body       ON TABLE post TYPE string;
DEFINE FIELD author     ON TABLE post TYPE record<user>;
DEFINE FIELD published  ON TABLE post TYPE bool DEFAULT false;
DEFINE FIELD tags       ON TABLE post TYPE set<string> DEFAULT [];
DEFINE FIELD created_at ON TABLE post TYPE datetime DEFAULT time::now() READONLY;
DEFINE FIELD updated_at ON TABLE post TYPE datetime VALUE time::now();

DEFINE INDEX idx_post_author ON TABLE post FIELDS author;
DEFINE INDEX idx_post_tags   ON TABLE post FIELDS tags;

-- Full-text search on posts
DEFINE ANALYZER post_analyzer TOKENIZERS class FILTERS lowercase, snowball(english);
DEFINE INDEX idx_post_title ON TABLE post FIELDS title FULLTEXT ANALYZER post_analyzer BM25 HIGHLIGHTS;
DEFINE INDEX idx_post_body  ON TABLE post FIELDS body  FULLTEXT ANALYZER post_analyzer BM25;

-- Comments (record links for simple ownership)
DEFINE TABLE comment SCHEMAFULL
    PERMISSIONS
        FOR select FULL
        FOR create WHERE $auth.id IS NOT NONE
        FOR update WHERE author = $auth.id
        FOR delete WHERE author = $auth.id OR $auth.role IN ["moderator", "admin"];

DEFINE FIELD text       ON TABLE comment TYPE string;
DEFINE FIELD author     ON TABLE comment TYPE record<user>;
DEFINE FIELD post       ON TABLE comment TYPE record<post>;
DEFINE FIELD parent     ON TABLE comment TYPE option<record<comment>>;  -- threaded replies
DEFINE FIELD created_at ON TABLE comment TYPE datetime DEFAULT time::now() READONLY;

DEFINE INDEX idx_comment_post ON TABLE comment FIELDS post;

-- Tags (optional metadata table)
DEFINE TABLE tag SCHEMAFULL PERMISSIONS FULL;
DEFINE FIELD name        ON TABLE tag TYPE string;
DEFINE FIELD description ON TABLE tag TYPE option<string>;
DEFINE INDEX idx_tag_name ON TABLE tag FIELDS name UNIQUE;

-- ---------------------------------------------------------------------------
-- 3. Graph Relations (Edge Tables)
-- ---------------------------------------------------------------------------

-- User follows User
DEFINE TABLE follows TYPE RELATION FROM user TO user
    PERMISSIONS
        FOR select FULL
        FOR create WHERE in = $auth.id
        FOR delete WHERE in = $auth.id;

DEFINE FIELD since         ON TABLE follows TYPE datetime DEFAULT time::now();
DEFINE FIELD notifications ON TABLE follows TYPE bool DEFAULT true;

-- Prevent self-follows
DEFINE FIELD in  ON TABLE follows TYPE record<user> ASSERT $value != out;
DEFINE FIELD out ON TABLE follows TYPE record<user>;

-- Unique constraint: can only follow someone once
DEFINE INDEX idx_follows_unique ON TABLE follows FIELDS in, out UNIQUE;

-- User likes Post
DEFINE TABLE likes TYPE RELATION FROM user TO post
    PERMISSIONS
        FOR select FULL
        FOR create WHERE in = $auth.id
        FOR delete WHERE in = $auth.id;

DEFINE FIELD created_at ON TABLE likes TYPE datetime DEFAULT time::now();

-- One like per user per post
DEFINE INDEX idx_likes_unique ON TABLE likes FIELDS in, out UNIQUE;

-- User mentions User (in a post)
DEFINE TABLE mentions TYPE RELATION FROM post TO user
    PERMISSIONS FOR select FULL;

DEFINE FIELD context ON TABLE mentions TYPE option<string>;

-- ---------------------------------------------------------------------------
-- 4. Events
-- ---------------------------------------------------------------------------

-- Notify on new follower
DEFINE EVENT new_follower ON TABLE follows
    WHEN $event = "CREATE"
    THEN (
        CREATE notification SET
            user = $after.out,
            type = "new_follower",
            message = "You have a new follower",
            source = $after.in,
            read = false,
            created_at = time::now()
    );

-- Notify on post like
DEFINE EVENT post_liked ON TABLE likes
    WHEN $event = "CREATE"
    THEN {
        LET $post_author = (SELECT author FROM post WHERE id = $after.out)[0].author;
        IF $post_author != $after.in {
            CREATE notification SET
                user = $post_author,
                type = "post_liked",
                message = "Someone liked your post",
                source = $after.in,
                read = false,
                created_at = time::now();
        };
    };

-- Audit log for post deletions
DEFINE EVENT post_deleted ON TABLE post
    WHEN $event = "DELETE"
    THEN (
        CREATE audit_log SET
            table = "post",
            record_id = $before.id,
            action = "DELETE",
            deleted_by = $auth.id ?? "system",
            snapshot = $before,
            deleted_at = time::now()
    );

-- Notifications table
DEFINE TABLE notification SCHEMAFULL
    PERMISSIONS
        FOR select WHERE user = $auth.id
        FOR update WHERE user = $auth.id
        FOR delete WHERE user = $auth.id
        FOR create NONE;

DEFINE FIELD user       ON TABLE notification TYPE record<user>;
DEFINE FIELD type       ON TABLE notification TYPE string;
DEFINE FIELD message    ON TABLE notification TYPE string;
DEFINE FIELD source     ON TABLE notification TYPE option<record<user>>;
DEFINE FIELD read       ON TABLE notification TYPE bool DEFAULT false;
DEFINE FIELD created_at ON TABLE notification TYPE datetime DEFAULT time::now() READONLY;

DEFINE INDEX idx_notif_user ON TABLE notification FIELDS user;

-- Audit log table
DEFINE TABLE audit_log SCHEMAFULL PERMISSIONS NONE;
DEFINE FIELD table      ON TABLE audit_log TYPE string;
DEFINE FIELD record_id  ON TABLE audit_log TYPE record;
DEFINE FIELD action     ON TABLE audit_log TYPE string;
DEFINE FIELD deleted_by ON TABLE audit_log TYPE record | string;
DEFINE FIELD snapshot   ON TABLE audit_log FLEXIBLE TYPE object;
DEFINE FIELD deleted_at ON TABLE audit_log TYPE datetime;

-- ---------------------------------------------------------------------------
-- 5. Computed Views
-- ---------------------------------------------------------------------------

-- Follower/following counts (auto-maintained)
DEFINE TABLE user_stats AS
    SELECT
        in AS user,
        count() AS follower_count
    FROM follows
    GROUP BY in;

-- Popular posts (auto-maintained)
DEFINE TABLE post_like_counts AS
    SELECT
        out AS post,
        count() AS like_count
    FROM likes
    GROUP BY out;

-- ---------------------------------------------------------------------------
-- 6. Example Data
-- ---------------------------------------------------------------------------

CREATE user:alice SET
    email = "alice@example.com", username = "alice",
    pass = crypto::argon2::generate("password123"),
    display_name = "Alice", bio = "Software engineer & writer";

CREATE user:bob SET
    email = "bob@example.com", username = "bob",
    pass = crypto::argon2::generate("password456"),
    display_name = "Bob", bio = "Tech enthusiast";

CREATE user:charlie SET
    email = "charlie@example.com", username = "charlie",
    pass = crypto::argon2::generate("password789"),
    display_name = "Charlie";

CREATE post:hello SET
    title = "Hello SurrealDB!", body = "This is my first post about SurrealDB.",
    author = user:alice, published = true, tags = ["surrealdb", "tutorial"];

CREATE post:graphs SET
    title = "Graph Databases Explained", body = "Graph databases model data as nodes and edges...",
    author = user:alice, published = true, tags = ["graphs", "databases"];

-- Graph relations
RELATE user:bob->follows->user:alice SET notifications = true;
RELATE user:charlie->follows->user:alice;
RELATE user:charlie->follows->user:bob;

RELATE user:bob->likes->post:hello;
RELATE user:charlie->likes->post:hello;
RELATE user:charlie->likes->post:graphs;

-- Comments
CREATE comment:c1 SET text = "Great intro!", author = user:bob, post = post:hello;
CREATE comment:c2 SET text = "Thanks!", author = user:alice, post = post:hello, parent = comment:c1;

-- ---------------------------------------------------------------------------
-- 7. Example Queries
-- ---------------------------------------------------------------------------

-- Full-text search for posts
SELECT title,
    search::score(1) AS relevance,
    search::highlight('<b>', '</b>', 1) AS highlighted
FROM post
WHERE title @1@ 'database'
ORDER BY relevance DESC;

-- Alice's followers (graph traversal)
SELECT <-follows<-user.display_name AS followers FROM user:alice;

-- Alice's feed: posts from people she follows
-- (if Alice followed anyone, this would return their posts)
SELECT ->follows->user->post[WHERE published = true].* AS feed FROM user:alice;

-- People who liked Alice's posts (2-hop traversal)
SELECT <-likes<-user.display_name AS likers FROM post WHERE author = user:alice;

-- Mutual followers (bidirectional)
SELECT ->follows->user<-follows<-user AS mutual FROM user:charlie;

-- Recommendations: "followers of people you follow also follow..."
SELECT ->follows->user<-follows<-user->follows->user.display_name AS suggested
FROM user:charlie;

-- Notification feed
SELECT * FROM notification WHERE user = user:alice AND read = false
ORDER BY created_at DESC LIMIT 20;

-- Live query: watch for new posts
LIVE SELECT * FROM post WHERE published = true;
