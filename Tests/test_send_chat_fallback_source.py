#!/usr/bin/env python3
import pathlib
import re
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Messages/MacOS-11+/BlueBubblesHelper/BlueBubblesHelper.m"


def method_body(source, signature):
    start = source.index(signature)
    end = source.index("\n}\n", start)
    return source[start:end]


class SendChatFallbackSourceTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = SOURCE.read_text()

    def test_send_path_resolves_chat_with_fallbacks(self):
        """Every Private API send goes through the fallback-aware lookup."""
        send = method_body(self.source, "+(void) sendMessage: (NSDictionary *) data transfers:")
        self.assertIn("[BlueBubblesHelper getChatForSend: data :transaction]", send)
        self.assertNotIn("getChat: data[@\"chatGuid\"]", send)

    def test_guid_lookup_stays_first_then_group_id_then_handle(self):
        """Chats the Mac knows by GUID must resolve exactly as before."""
        body = method_body(self.source, "+(IMChat *) getChatForSend:")
        guid = body.index("[BlueBubblesHelper getChat: data[@\"chatGuid\"] :nil]")
        group = body.index("existingChatWithGroupID:")
        handle = body.index("chatForIMHandle:")
        self.assertLess(guid, group)
        self.assertLess(group, handle)
        self.assertIn("@\"Chat does not exist!\"", body)

    def test_handle_fallback_is_one_to_one_only(self):
        """Ordinary fallback remains one-to-one; group creation has a separate explicit guard."""
        body = method_body(self.source, "+(IMChat *) getChatForSend:")
        self.assertIn("containsString:@\";-;\"]", body)
        self.assertIn("count] == 1", body)

    def test_group_creation_requires_explicit_flag_and_provisional_guid(self):
        """Only an intentional new-group target may create a chat from multiple handles."""
        body = method_body(self.source, "+(IMChat *) getChatForSend:")
        self.assertIn('data[@"createGroup"]', body)
        self.assertIn('hasPrefix:@"new-group;-;"]', body)
        self.assertIn("count] > 1", body)
        self.assertIn("chatForIMHandles:", body)

    def test_group_creation_accepts_only_known_services(self):
        """Malformed service values must not silently fall through to SMS."""
        body = method_body(self.source, "+(IMChat *) getChatForSend:")
        self.assertIn('[service isEqualToString:@"iMessage"] || [service isEqualToString:@"SMS"]', body)

    def test_group_creation_requires_distinct_nonempty_participants(self):
        """Duplicates, empty strings and whitespace cannot satisfy the group guard."""
        body = method_body(self.source, "+(IMChat *) getChatForSend:")
        self.assertIn("stringByTrimmingCharactersInSet:", body)
        self.assertIn("NSMutableSet<NSString*> *uniqueParticipants", body)
        self.assertIn("[uniqueParticipants count] > 1", body)
        self.assertIn("[handles count] == [uniqueParticipants count]", body)

    def test_group_creation_rejects_unresolved_handles(self):
        """Every distinct validated participant must resolve before chat creation."""
        body = method_body(self.source, "+(IMChat *) getChatForSend:")
        self.assertIn("if (handle == nil)", body)
        self.assertIn("[handles removeAllObjects]", body)
        self.assertLess(body.index("if (handle == nil)"), body.index("chatForIMHandles:"))

    def test_plain_guid_lookup_is_unchanged(self):
        """Non-send actions keep the original GUID-only lookup."""
        body = method_body(self.source, "+(IMChat *) getChat: (NSString *) guid")
        self.assertNotIn("GroupID", body)
        self.assertNotIn("IMHandle", body)


if __name__ == "__main__":
    unittest.main(verbosity=2)
