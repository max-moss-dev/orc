import assert from "node:assert/strict";
import test from "node:test";
import {classifyMedia, isSiteImage, mediaMessage} from "../chrome/media.mjs";

test("Classifies Pinterest pins and drops tracking parameters", () => {
    const pin = classifyMedia("https://nl.pinterest.com/pin/123456789/?utm_source=x");
    assert.deepEqual([pin.site, pin.kind, pin.url], ["pinterest", "pin", "https://www.pinterest.com/pin/123456789/"]);
    assert.equal(classifyMedia("https://www.pinterest.com/someone/board/"), null);
    assert.equal(classifyMedia("https://pinterest.com.evil.org/pin/1/"), null);
    assert.equal(classifyMedia("http://www.pinterest.com/pin/1/"), null);
});

test("Classifies Instagram posts and reels", () => {
    assert.equal(classifyMedia("https://www.instagram.com/p/Cabc_12-x/?igsh=1").url, "https://www.instagram.com/p/Cabc_12-x/");
    assert.equal(classifyMedia("https://www.instagram.com/reel/Cabc_12-x/").kind, "reel");
    assert.equal(classifyMedia("https://www.instagram.com/someone/p/Cabc_12-x/").url, "https://www.instagram.com/p/Cabc_12-x/");
    assert.equal(classifyMedia("https://www.instagram.com/someone/"), null);
    assert.equal(classifyMedia("https://www.instagram.com/direct/inbox/"), null);
    assert.equal(classifyMedia("https://www.instagram.com/stories/someone/1234567890/"), null);
});

test("Classifies YouTube watch pages, Shorts and short links", () => {
    const watch = classifyMedia("https://www.youtube.com/watch?v=dQw4w9WgXcQ&t=30s&list=PL1");
    assert.equal(watch.url, "https://www.youtube.com/watch?v=dQw4w9WgXcQ");
    assert.equal(watch.thumbnailURL, "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg");
    assert.equal(classifyMedia("https://m.youtube.com/watch?v=dQw4w9WgXcQ").site, "youtube");
    assert.equal(classifyMedia("https://www.youtube.com/shorts/abcDEF12345").kind, "short");
    assert.equal(classifyMedia("https://youtu.be/dQw4w9WgXcQ").url, "https://www.youtube.com/watch?v=dQw4w9WgXcQ");
    assert.equal(classifyMedia("https://www.youtube.com/watch?v=short"), null);
    assert.equal(classifyMedia("https://www.youtube.com/feed/subscriptions"), null);
    assert.equal(classifyMedia("https://example.com/watch?v=dQw4w9WgXcQ"), null);
    assert.equal(classifyMedia("not a url"), null);
});

test("Accepts pictures only from the three sites over https", () => {
    assert.ok(isSiteImage("https://i.pinimg.com/736x/a/b.jpg"));
    assert.ok(isSiteImage("https://scontent-ams4-1.cdninstagram.com/v/x.jpg"));
    assert.ok(!isSiteImage("https://evil.example/pinimg.com.jpg"));
    assert.ok(!isSiteImage("http://i.pinimg.com/a.jpg"));
    assert.ok(!isSiteImage(undefined));
});

test("Builds the bridge message and keeps the full image to Pinterest", () => {
    const group = "0b9e6f3e-1c1e-4b5e-9b1b-6a1f2a3b4c5d";
    const pin = mediaMessage({pageURL: "https://www.pinterest.com/pin/9/", title: "  A\n cosy room ", imageURL: "https://i.pinimg.com/736x/a/b.jpg"},
        {saveImage: true, collectionId: group});
    assert.equal(pin.title, "A cosy room");
    assert.equal(pin.saveImage, true);
    assert.equal(pin.imageURL, "https://i.pinimg.com/736x/a/b.jpg");
    assert.equal(pin.collectionId, group);
    const video = mediaMessage({pageURL: "https://www.youtube.com/watch?v=dQw4w9WgXcQ", imageURL: "https://i.ytimg.com/vi/x/y.jpg"}, {saveImage: true, collectionId: "../x"});
    assert.equal(video.saveImage, undefined);
    assert.equal(video.collectionId, undefined);
    assert.equal(video.thumbnailURL, "https://i.ytimg.com/vi/dQw4w9WgXcQ/hqdefault.jpg");
    const link = mediaMessage({linkURL: "https://www.instagram.com/p/Cabc_12-x/", pageURL: "https://www.instagram.com/"});
    assert.equal(link.site, "instagram");
    assert.equal(mediaMessage({pageURL: "https://www.youtube.com/"}), null);
});
