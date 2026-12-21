/* SPDX-License-Identifier: MIT */

/* One stable comparison key per literal spelling. No assumption about
 * distinctness, case folding or pointer identity between spellings. */
typedef enum WpTokenWord
{
	WP_KW_WALK, WP_KW_TRAIL, WP_KW_SIMPLE, WP_KW_ACYCLIC,
	WP_KW_ORDER, WP_KW_OFFSET, WP_KW_SKIP, WP_KW_LIMIT,
	WP_KW_INSERT, WP_KW_SET, WP_KW_REMOVE, WP_KW_DELETE,
	WP_KW_DETACH, WP_KW_NODETACH, WP_KW_MATCH, WP_KW_OPTIONAL,
	WP_KW_RETURN, WP_KW_SESSION, WP_KW_FINISH, WP_KW_SELECT,
	WP_KW_USE, WP_KW_FILTER, WP_KW_LET, WP_KW_FOR,
	WP_KW_CALL, WP_KW_AT, WP_KW_CREATE, WP_KW_DROP,
	WP_KW_LABEL, WP_KW_LABELS, WP_KW_IS, WP_KW_IMPLIES,
	WP_KW_NOT, WP_KW_LABELED
} WpTokenWord;

/*@ axiomatic TokenWords {
      logic char *keyword_text(integer id);
    }
*/
/*@ assigns \result \from id;
    ensures \result == keyword_text(id);
    ensures valid_read_string(\result);
*/
extern const char *wp_token_word(WpTokenWord id);

/* Normal scanner returns in ordinary execution. A cursor denotes
 * the next observation in this parse, including path mode. EOF may repeat.
 * A missing separator can prevent a normal return. No token kind,
 * case-folding outcome or cursor advance is prescribed here. The
 * flagging pass can mutate a shared list and is excluded from calls
 * which need a lexer or separator read. */
/*@ axiomatic ScannerResult {
      logic integer scanned_kind(char *pos, integer path);
      logic char *scanned_text(char *pos, integer path);
      logic char *scanned_end(char *pos, integer path);
      logic integer next_nonseparator(char *pos);
    }
*/
/*@ requires \valid_read(p) && p->flags == \null;
    assigns \result \from p,*p;
    ensures \valid_read(\result) && *\result == next_nonseparator(p->cursor);
*/
extern const char *skip_separators(const GqlParser *p);
/*@ requires \valid(p) && p->flags == \null;
    assigns p->start,p->cursor,p->text \from p,*p;
    assigns p->token,p->quoted_length;
    ensures p->cursor == scanned_end(\old(p->cursor),\old(p->in_path_expression));
    ensures p->token == scanned_kind(\old(p->cursor),\old(p->in_path_expression));
    ensures p->text == scanned_text(\old(p->cursor),\old(p->in_path_expression));
    ensures p->token == TOKEN_IDENTIFIER ==> valid_read_string(p->text);
*/
extern void next_token(GqlParser *p);
/*@ requires \valid_read(p) && p->flags == \null;
    assigns \nothing;
*/
extern void wp_no_feature_sink(const GqlParser *p);
#define flag_feature(p,id,start) wp_no_feature_sink(p)
#define parse_error(...) wp_record_error()
#define GQL_TOKEN_WORD(name) wp_token_word(WP_KW_##name)
#include "../../src/query/token_checks.h"
#undef GQL_TOKEN_WORD
#undef parse_error
#undef flag_feature
