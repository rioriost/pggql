/* SPDX-License-Identifier: MIT */

/* Compile the production planner's types and inline functions directly.
 * No PostgreSQL parser, allocation or other server code is verified here. */
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>

typedef uint8_t uint8;
typedef uint16_t uint16;
typedef uint32_t uint32;
typedef int64_t int64;
typedef double float8;
typedef uint32_t Oid;
typedef uintptr_t Datum;
typedef struct Bitmapset Bitmapset;
typedef struct Jsonb Jsonb;
typedef struct varlena bytea;
typedef struct varlena text;
typedef struct HTAB HTAB;
typedef struct List List;
typedef struct HeapTupleData *HeapTuple;
typedef struct TupleDescData *TupleDesc;
typedef struct StringInfoData *StringInfo;
typedef struct NumericData *Numeric;
/* Model one successful call per proof. Each constructor gets a fresh,
 * writable object of its own type. The harness models neither allocator
 * failures nor the lifetime of the resulting object. Size mismatches
 * must fail at compile time even under the typed adapter. */
extern struct GqlPredicate wp_predicate;
extern struct GqlIterationFilter wp_filter;
#define palloc(n) ((void) sizeof(char[(n) == sizeof(wp_filter) ? 1 : -1]), &wp_filter)
#define palloc0(n) ((void) sizeof(char[(n) == sizeof(wp_predicate) ? 1 : -1]), &wp_predicate)
#define GQL_IDENTIFIER_BUFSIZE (127 * 4 + 1)
#define Max(a,b) ((a) > (b) ? (a) : (b))
#define Min(a,b) ((a) < (b) ? (a) : (b))
/* Model the planner's bounded binding slots. Only the header and the
 * occupied part of this trailing array are read by the lookup. */
#define FLEXIBLE_ARRAY_MEMBER GQL_QUERY_MAX_INPUT_COLUMNS
#define NIL ((List *) 0)
#define OidIsValid(oid) ((oid) != 0)
/* Only equality matters in the carrier algebra. PostgreSQL supplies
 * distinct nonzero OIDs. Exercise the real identifiers in test/types.c. */
enum
{
	INT4OID = 1, INT8OID, NUMERICOID, FLOAT8OID, TEXTOID, BYTEAOID, BOOLOID,
	DATEOID, TIMEOID, TIMETZOID, TIMESTAMPOID, TIMESTAMPTZOID, JSONBOID, INTERVALOID
};
#include "../../src/query/query.h"
/* The binary width asserted in the server build is a WP precondition. */
#define Assert(condition) ((void) 0)
/* The descriptor precision helpers and record readers share inline
 * layout predicates. Include them here once to keep one WP definition
 * per production function. */
/* boolean is a reserved ACSL word. Rename the member only. */
#define boolean boolean_field
#include "../../src/record_layout.h"
#undef boolean
#include "../../src/exact_scalar.h"
#include "../../src/query/character_domain.h"
#include "../../src/query/decimal_domain.h"
#include "../../src/query/assignment_domain.h"
#include "../../src/query/truth_domain.h"
#include "../../src/property_map.h"
#include "../../src/query/descriptor_rank.h"
/* Check that the invalid-family error is unreachable on the declared domain.
 * Formatted strings are opaque. Only descriptor dimensions are proved. */
// codeql[cpp/commented-out-code]
/*@ requires \false; // @{
    assigns \nothing; // @{
*/
extern void wp_invalid_family(void);
#define elog(...) wp_invalid_family()
#define pg_unreachable() return 0
// codeql[cpp/commented-out-code]
/*@ assigns \result \from \nothing; // @{
*/
extern const char *wp_render_name(void);
#define psprintf(...) wp_render_name()
#include "../../src/query/descriptor_inspection.h"
#undef elog
#undef pg_unreachable
#undef psprintf
/* Independent typed storage for a single descriptor construction. */
extern GqlValueType wp_value;
extern GqlTypeField wp_field;
extern GqlValueType wp_variant_value;
#define WP_DESCRIPTOR_OBJECT_GqlTypeField (&wp_field)
#define WP_DESCRIPTOR_OBJECT_GqlValueType (&wp_variant_value)
#define palloc_object(t) WP_DESCRIPTOR_OBJECT_##t
#define palloc0_object(t) ((void) sizeof(char[sizeof(t) == sizeof(wp_value) ? 1 : -1]), &wp_value)
#define elog(...) wp_invalid_family()
#include "../../src/query/descriptor_constructors.h"
#undef elog
#include "../../src/query/count_domain.h"
#include "average_scale_model.h"
typedef struct MemoryContextData *MemoryContext;
#define pg_attribute_unused()
/* PostgreSQL encodings for 42000 and 42804, checked in test/types.c. */
#define ERRCODE_SYNTAX_ERROR_OR_ACCESS_RULE_VIOLATION 132
#define ERRCODE_DATATYPE_MISMATCH 67141764
#include "../../src/query/parse_domain.h"
#include "../../src/query/record_width.h"
#define InvalidOid ((Oid) 0)
#define MaxTupleAttributeNumber 1664
#include "../../src/query/plan_domain.h"
typedef struct Tuplestorestate Tuplestorestate;
#define C_COLLATION_OID 950
/*@ axiomatic TypeCollation {
      logic integer wp_type_collation(integer oid);
    }
*/
/*@ assigns \nothing;
    ensures \result == wp_type_collation(oid);
*/
extern Oid get_typcollation(Oid oid);
/* PostgreSQL's ERROR aborts the current query. The executor limit
 * checks pass the SQLSTATE in the first diagnostic field. Message and
 * hint formatting are outside the control-flow contract. */
#define ERROR 21
#define ERRCODE_PROGRAM_LIMIT_EXCEEDED 261 /* 54000 */
// codeql[cpp/commented-out-code]
/*@ assigns \nothing; // @{
    ensures level == ERROR && sqlstate == ERRCODE_PROGRAM_LIMIT_EXCEEDED ==> \false; // @{
*/
extern void wp_executor_limit_error(int level, int sqlstate);
#define errcode(sqlstate) (sqlstate)
#define WP_EXECUTOR_SQLSTATE(sqlstate, ...) (sqlstate)
#define ereport(level, fields) wp_executor_limit_error(level, WP_EXECUTOR_SQLSTATE fields)
#include "../../src/query/execute_domain.h"
#undef ereport
#undef WP_EXECUTOR_SQLSTATE
#undef errcode
#undef ERRCODE_PROGRAM_LIMIT_EXCEEDED
#undef ERROR

/* The separate shortest-path accounting model needs only non-return. */
/*@ assigns \nothing;
    ensures \false;
*/
extern void wp_path_limit_error(void);

/* One stable server comparison per pair of strings. Case folding and
 * collation are external. The two lookup loops are production code. */
#include <string.h>
/*@ axiomatic PropertyNames {
      logic integer property_name_cmp{L}(char *a, char *b)
        reads a[0..strlen(a)], b[0..strlen(b)];
    }
*/
/*@ requires valid_read_string(a) && valid_read_string(b);
    assigns \nothing;
    ensures \result == property_name_cmp(a,b);
*/
extern int pg_strcasecmp(const char *a, const char *b);
#define lengthof(a) (sizeof(a) / sizeof((a)[0]))
#include "../../src/query/property_types.h"

/* Name storage is not read by the dispatch helpers. The PostgreSQL
 * encodings for 02000 and 00001 are checked by test/types.c. */
typedef struct NameData { char data[64]; } NameData;
#define WP_STATUS_CHAR(c) (((c) - '0') & 63)
#define MAKE_SQLSTATE(a,b,c,d,e) (WP_STATUS_CHAR(a) | (WP_STATUS_CHAR(b) << 6) | \
	(WP_STATUS_CHAR(c) << 12) | (WP_STATUS_CHAR(d) << 18) | (WP_STATUS_CHAR(e) << 24))
#define ERRCODE_NO_DATA 128
#define elog(...) wp_invalid_family()
#include "../../src/query/request_context.h"
#include "../../src/query/request_dispatch.h"
#undef elog

/* Only the normal, uninterrupted path affects the local counters.
 * A budget overrun must be unreachable within the specified bounds. */
typedef struct GqlBfsDirect GqlBfsDirect;
#include "../../src/query/shortest_frontier.h"
typedef struct SPIPlan *SPIPlanPtr;
#define CHECK_FOR_INTERRUPTS() ((void) 0)
#define close_direct_scan(...) wp_invalid_family()
#define ereport(...) wp_path_limit_error()
#include "../../src/query/shortest_budget.h"
#include "shortest_qualification_model.h"
#include "shortest_cut_model.h"

/* A fixed PostgreSQL descriptor list observed through its public
 * accessors. Its length and pointer sequence are stable throughout
 * one search. WP checks every index before calling list_nth. */
/*@ axiomatic TypeMembers {
      logic integer type_count(List *m);
      logic GqlValueType *type_member(List *m, integer i);
    }
*/
/*@ assigns \nothing;
    ensures 0 <= \result == type_count(m);
    ensures m == \null ==> \result == 0;
*/
extern int list_length(const List *m);
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m, i;
    ensures \result == type_member(m,i);
*/
extern GqlValueType *list_nth(const List *m, int i);
#include "pair_ranks_model.h"
#include "rank_placement_model.h"
#include "rank_compaction_model.h"
#include "../../src/query/union_votes.h"
#define PG_INT32_MAX INT32_MAX
#include "../../src/query/descriptor_members.h"
#include "../../src/query/type_decision.h"

/* Stable observations of one invocation on canonical records. The
 * precondition in descriptor_fields.h links every possible match to
 * the sign returned by the external bytewise comparator. */
/*@ axiomatic DescriptorFields {
      logic GqlTypeField *record_field(List *m, integer i);
      logic integer key_position(List *m, char *key);
      logic integer key_cmp(char *a, char *b);
      logic char *label_at(List *m, integer i);
      logic integer prefix_length(List *a, List *b);
    }
*/
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == record_field(m,i);
*/
extern GqlTypeField *wp_field_at(const List *m, int i);
/*@ requires valid_read_string(a) && valid_read_string(b);
    assigns \nothing;
    ensures \result == key_cmp(a,b);
*/
extern int wp_key_cmp(const char *a, const char *b);
#define list_nth(m,i) wp_field_at(m,i)
#define strcmp(a,b) wp_key_cmp(a,b)
#undef ereport
/* Both reports leave the current operation. */
/*@ assigns \nothing;
    ensures \false;
*/
extern void wp_record_error(void);
#define ereport(...) wp_record_error()
#define elog(...) wp_record_error()
/* Typed projections of PostgreSQL pointer cells. The field and label
 * comparators see different lists. Neither inspects the other view. */
typedef struct ListCell {
    GqlTypeField *field;
    char *label;
} ListCell;
#define lfirst(c) ((c)->field)
#include "../../src/query/descriptor_fields.h"
/* The extra proof argument identifies the source descriptor before
 * the copy. The call has to prove the entire first argument is that
 * descriptor with only its outer nullability replaced. adjusted_rank
 * denotes this external call's result for the two immutable sites. */
/*@ axiomatic PropertyRank {
      logic integer first_mismatch(List *a, List *b);
      logic integer adjusted_rank(GqlValueType *source, GqlValueType *target);
    }
*/
/*@ requires \valid_read(a) && \valid_read(b) && \valid_read(source);
    requires *a == { *source \with .nullable = b->nullable };
    assigns \nothing;
    ensures \result == adjusted_rank(source,b);
*/
extern int wp_property_rank(const GqlValueType *a, const GqlValueType *b, const GqlValueType *source);
#define gql_type_precedence(a,b) wp_property_rank(a,b,actual)
#include "../../src/query/property_shape.h"
#undef gql_type_precedence
#undef lfirst
#undef list_nth
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == label_at(m,i);
*/
extern char *wp_label_at(const List *m, int i);
#define lfirst(c) ((c)->label)
#define list_nth(m,i) wp_label_at(m,i)
#include "../../src/query/descriptor_labels.h"
/* label_position is constrained by every actual pairwise comparison
 * in the canonical-order precondition, including missing labels. */
/*@ axiomatic GraphLabelPositions {
      logic integer label_position(List *a, List *b, integer i);
    }
*/
#include "../../src/query/type_labels.h"
#undef lfirst
#undef list_nth
#undef strcmp

/* qsort supplies GqlBindingColumn objects through an untyped callback.
 * Observe the same bytewise comparison used for descriptor names. */
/*@ requires valid_read_string(a) && valid_read_string(b);
    assigns \nothing;
    ensures \result == key_cmp(a,b);
*/
extern int wp_binding_alias_cmp(const char *a, const char *b);
#define strcmp wp_binding_alias_cmp
#define GQL_BINDING_COLUMN_ARG GqlBindingColumn
#include "../../src/query/binding_column_order.h"
#undef strcmp
#include "../../src/query/input_column_layout.h"

#undef elog

/* The typed allocator supplies separate zeroed slots. Forward the
 * nested record and default ANY to the production initializer. */
extern GqlValueType wp_unit, wp_any_element;

/* PostgreSQL sorts a copied list in place. Keep a distinct immutable
 * observation for each phase so no write to the input can be assumed.
 * The server guarantees a nondecreasing permutation, never strictness. */
/*@ axiomatic DescriptorCopies {
      logic List *copied_list(List *m);
      logic List *sorted_fields(List *m);
      logic List *sorted_labels(List *m);
      logic integer endpoint_rank(GqlValueType *source, GqlValueType *target);
      logic List *ordered_elements(List *m);
    }
*/
/*@ requires m == \null || named_fields(m);
    assigns \result \from m;
    ensures \result == copied_list(m);
    ensures \result == \null <==> m == \null;
    ensures \result != \null ==> \result != m;
    ensures type_count(\result) == type_count(m);
    ensures named_fields(\result);
    ensures \forall integer i; 0 <= i < type_count(m) ==> record_field(m,i) == record_field(\result,i);
*/
extern List *wp_copy_fields(const List *m);
/*@ requires named_fields(m);
    assigns \result \from m;
    ensures \result == sorted_fields(m);
    ensures \result == \null <==> m == \null;
    ensures type_count(\result) == type_count(m);
    ensures named_fields(\result);
    ensures \forall integer i; 0 <= i < type_count(\result) ==>
            (\exists integer j; 0 <= j < type_count(m) && record_field(\result,i) == record_field(m,j));
    ensures \forall integer i; 1 <= i < type_count(\result) ==>
            key_cmp(record_field(\result,i-1)->name,record_field(\result,i)->name) <= 0;
*/
extern List *wp_sort_field_order(List *m);
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \valid_read(\result) && \result->field == record_field(m,i);
*/
extern const ListCell *wp_field_cell(const List *m, int i);
#define gql_value_type(f,n) init_value_type(&wp_unit,f,n)
#define list_copy wp_copy_fields
#define list_sort(m,cmp) ((m) = wp_sort_##cmp(m))
#define list_nth_cell wp_field_cell
#include "../../src/query/record_constructor.h"
#undef gql_value_type
#undef list_copy
#undef list_nth_cell
#undef list_sort

/* Labels use the same two server operations on a distinct typed
 * projection. Indexing and duplicate rejection are production code. */
/*@ requires m == \null || label_names(m);
    assigns \result \from m;
    ensures \result == copied_list(m);
    ensures \result == \null <==> m == \null;
    ensures \result != \null ==> \result != m;
    ensures 0 <= type_count(\result) == type_count(m);
    ensures label_names(\result);
    ensures \forall integer i; 0 <= i < type_count(m) ==> label_at(m,i) == label_at(\result,i);
*/
extern List *wp_copy_labels(const List *m);
/*@ requires label_names(m);
    assigns \result \from m;
    ensures \result == sorted_labels(m);
    ensures \result == \null <==> m == \null;
    ensures type_count(\result) == type_count(m);
    ensures label_names(\result);
    ensures \forall integer i; 0 <= i < type_count(\result) ==>
            (\exists integer j; 0 <= j < type_count(m) && label_at(\result,i) == label_at(m,j));
    ensures \forall integer i; 1 <= i < type_count(\result) ==>
            key_cmp(label_at(\result,i-1),label_at(\result,i)) <= 0;
*/
extern List *wp_sort_label_order(List *m);
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \valid_read(\result) && \result->label == label_at(m,i);
*/
extern const ListCell *wp_label_cell(const List *m, int i);
/*@ requires \valid_read(a) && \valid_read(b);
    assigns \nothing;
    ensures \result == endpoint_rank(a,b);
*/
extern int wp_endpoint_rank(const GqlValueType *a, const GqlValueType *b);
/*@ assigns \result \from m;
    ensures \result == ordered_elements(m);
*/
extern List *wp_order_elements(List *m);
#define list_copy wp_copy_labels
#define list_sort(m,cmp) ((m) = wp_sort_##cmp(m))
#define list_nth_cell wp_label_cell
#define gql_type_precedence wp_endpoint_rank
#define gql_order_types wp_order_elements
#define elog(...) wp_record_error()
#include "../../src/query/reference_constructor.h"
#undef elog
#undef gql_order_types
#undef gql_type_precedence
#undef list_nth_cell
#undef list_sort
#undef list_copy

#define gql_value_type(f,n) ((f) == GQL_TYPED_ANY ? init_value_type(&wp_any_element,f,n) : gql_value_type(f,n))
/*@ axiomatic RootRows {
      logic List *root_row(List *m);
    }
*/
/*@ assigns \result \from row;
    ensures \result != \null && type_count(\result) == 1 && root_row(\result) == row;
*/
extern List *wp_single_row(List *row);
#define list_make1 wp_single_row
#include "../../src/query/descriptor_defaults.h"
#undef gql_value_type
#undef list_make1

/* Each append observes a new logical list version. PostgreSQL can reuse
 * storage, but the constructors here read only the latest version. */
/*@ axiomatic FieldLists {
      logic List *preferred_copy(List *m);
      logic integer field_slot(List *m, GqlTypeField *f);
    }
    predicate contains_field(List *m, GqlTypeField *f) =
      0 <= field_slot(m,f) < type_count(m) && record_field(m,field_slot(m,f)) == f;
*/
/*@ requires 0 <= type_count(m) < INT32_MAX;
    requires f != \null;
    assigns \result \from m,f;
    ensures \result != \null && type_count(\result) == type_count(m) + 1;
    ensures record_field(\result,type_count(m)) == f;
    ensures \forall integer k; 0 <= k < type_count(m) ==> record_field(\result,k) == record_field(m,k);
    ensures \forall GqlTypeField *p; contains_field(\result,p) <==> contains_field(m,p) || p == f;
*/
extern List *wp_append_field(List *m, GqlTypeField *f);
/* An amended record and a new unit row can coexist. The
 * constructor for the latter must not overwrite the former. */
extern GqlValueType wp_merge;
/* Unconstrained source index, never read or written by the algorithm.
 * The retention proof is pointwise at this arbitrary index. */
/*@ axiomatic RetentionIndex {
      logic integer wp_slot;
    }
*/
#define gql_value_type(f,n) init_value_type(&wp_merge,f,n)
/*@ assigns \result \from m;
    ensures \result == preferred_copy(m);
    ensures \result == \null <==> m == \null;
    ensures \result != \null ==> \result != m && \result != sorted_fields(copied_list(m));
    ensures type_count(\result) == type_count(m);
    ensures \forall integer i; 0 <= i < type_count(m) ==> record_field(m,i) == record_field(\result,i);
*/
extern List *wp_copy_preference(const List *m);
#define list_copy wp_copy_preference
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == record_field(m,i) && contains_field(m,\result);
*/
extern GqlTypeField *wp_member_at(const List *m, int i);
#define list_nth wp_member_at
#define lappend wp_append_field
#define strcmp wp_key_cmp
#define elog(...) wp_record_error()
#include "../../src/query/working_records.h"
#include "../../src/query/child_records.h"
#include "../../src/query/item_sites.h"
#undef elog
#undef strcmp
#undef lappend
#undef list_nth
#undef list_copy
#undef gql_value_type
#include "implicit_call_inputs_model.h"

/*@ axiomatic CatalogStatements {
      logic GqlGraphDdl *ddl_at(List *m, integer i);
    }
*/
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == ddl_at(m,i);
*/
extern GqlGraphDdl *wp_ddl_at(const List *m, int i);
#define list_nth(m,i) wp_ddl_at(m,i)
#include "../../src/query/graph_ddl_sequence.h"
#undef list_nth

#define parse_error(...) wp_record_error()
#include "../../src/query/type_implication.h"
#undef parse_error
#define gql_type_precedence wp_endpoint_rank
#include "../../src/query/edge_implication.h"
#undef gql_type_precedence

/* Immutable typed views of the planner's lists. As for record fields,
 * the implementation must prove each access stays inside its list. */
/*@ axiomatic ProjectionLists {
      logic GqlExpr *projection_at(List *m, integer i);
      logic GqlOrderKey *first_order_key(List *m);
      logic integer array_oid(integer element);
    }
*/
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == projection_at(m,i);
*/
extern GqlExpr *wp_projection_at(const List *m, int i);
/*@ requires 0 < type_count(m);
    assigns \result \from m;
    ensures \result == first_order_key(m);
*/
extern GqlOrderKey *wp_first_order_key(const List *m);
/*@ assigns \result \from element;
    ensures \result == array_oid(element);
*/
extern Oid get_array_type(Oid element);
#define list_nth wp_projection_at
#define linitial wp_first_order_key
#define strcmp wp_key_cmp
#define elog(...) wp_record_error()
#include "../../src/query/order_checks.h"
#include "../../src/query/projection_checks.h"
#undef elog
#undef strcmp
#undef linitial
#undef list_nth

/* Immutable typed observations of planner lists. Each accessor
 * requires an in-range index. The host supplies the pointer sequence. */
/*@ axiomatic PlanEntries {
      logic GqlOrderKey *sort_key_at(List *m, integer i);
      logic GqlConstructorItem *item_at(List *m, integer i);
      logic GqlTypeTest *shape_field(List *m, integer i);
    }
*/
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == sort_key_at(m,i);
*/
extern GqlOrderKey *wp_order_at(const List *m, int i);
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == item_at(m,i);
*/
extern GqlConstructorItem *wp_item_at(const List *m, int i);
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == shape_field(m,i);
*/
extern GqlTypeTest *wp_shape_field(const List *m, int i);
#define list_nth wp_projection_at
#define elog(...) wp_record_error()
#define lfirst(c) ((c)->label)
#define strcmp wp_key_cmp
/* The same immutable bitmap backs iteration and membership. A negative
 * sentinel signals exhaustion, independently of its concrete value. */
/*@ axiomatic PatternBitmap {
      predicate pattern_bit(Bitmapset *m, integer pos);
    }
*/
/*@ requires pos >= 0;
    assigns \result \from m,pos;
    ensures \result <==> m != \null && pattern_bit(m,pos);
*/
extern bool bms_is_member(int pos, const Bitmapset *m);
/*@ requires previous >= -1;
    assigns \result \from m,previous;
    ensures \result >= 0 ==> m != \null && \result > previous && pattern_bit(m,\result);
    ensures \forall integer i; m != \null && previous < i <= 2147483647 && pattern_bit(m,i) ==>
            0 <= \result <= i;
*/
extern int bms_next_member(const Bitmapset *m, int previous);
#include "../../src/query/binding_checks.h"
#undef strcmp
#undef lfirst
#undef elog
#undef list_nth
#define lfirst(c) (c)
#define list_nth wp_order_at
#define list_nth_cell wp_projection_at
#include "../../src/query/sort_checks.h"
#undef list_nth_cell
#undef list_nth
#include "../../src/query/member_checks.h"
enum { ANYARRAYOID = 100, RECORDOID };
#define list_nth wp_item_at
#define list_nth_cell wp_shape_field
#define strcmp wp_key_cmp
#define linitial(m) wp_item_at(m,0)
#define llast(m) wp_item_at(m,list_length(m)-1)
#include "../../src/query/constructor_checks.h"
#undef llast
#undef linitial
#undef strcmp
#undef list_nth_cell
#undef list_nth
#undef lfirst
typedef int32_t int32;
#define ereport(...) wp_record_error()
#define check_stack_depth() ((void) 0)
#include "../../src/query/assignment_word.h"
#undef check_stack_depth
#undef ereport

#define strcmp wp_key_cmp
#define linitial(m) wp_label_at(m,0)
#define list_nth wp_projection_at
/* Byte comparison is needed only on equal-length source slices. */
/*@ predicate equal_bytes{L}(char *a, char *b, integer n) =
      \forall integer i; 0 <= i < n ==> a[i] == b[i];
*/
/*@ requires \valid_read(a+(0..n-1)) && \valid_read(b+(0..n-1));
    assigns \result \from n,a[0..n-1],b[0..n-1];
    ensures (\result == 0) <==> equal_bytes(a,b,n);
*/
extern int wp_compare_bytes(const char *a, const char *b, size_t n);
#include "table_projection_model.h"
/* A single read of the server setting per policy decision. No axiom
 * picks the return value. Both modes must satisfy the same contract. */
/*@ axiomatic GroupingSetting {
      predicate legacy_grouping_enabled;
    }
*/
/*@ assigns \nothing;
    ensures \result <==> legacy_grouping_enabled;
*/
extern bool wp_legacy_grouping(void);
#define gql_legacy_return_grouping wp_legacy_grouping()
#define memcmp wp_compare_bytes
#include "../../src/query/result_checks.h"
#include "../../src/query/direct_projection_binding_type.h"
#include "../../src/query/comparison_view_kind.h"
/*@ axiomatic ConditionalArmObservation {
      logic Oid case_resolved_carrier(GqlScalarExpr *expr, boolean projection);
    }
*/
/* The resolver preserves the inspected links and returns the
 * carrier already observed for this (arm, context). Its recursive
 * analysis and any PostgreSQL state outside the model are assumptions. */
/*@ assigns \nothing;
    ensures \result == case_resolved_carrier(expr,projection_carrier != 0);
*/
extern Oid scalar_type_for_context(const GqlScalarExpr *expr, bool projection_carrier);
#include "../../src/query/conditional_natural_type.h"
#include "plan_argument_slots_model.h"
#undef memcmp
#undef gql_legacy_return_grouping
#undef list_nth
#undef linitial
#undef strcmp
#include "query_graph_storage_model.h"

/* Index the same immutable local-mode list in the parser and planner. */
/*@ axiomatic PathModes {
      logic GqlPathModeRange *mode_at(List *m, integer i);
    }
*/
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == mode_at(m,i);
*/
extern GqlPathModeRange *wp_mode_at(const List *m, int i);
#define list_nth wp_mode_at
#include "../../src/query/numeric_lexeme.h"
#define memcmp wp_compare_bytes
#define strcmp wp_key_cmp
#define parse_error(...) wp_record_error()
typedef struct { GqlConstructorItem *item; } WpConstructorCell;
#define ListCell WpConstructorCell
#define lfirst(c) ((c)->item)
#include "../../src/query/parse_capture.h"
#undef lfirst
#undef ListCell
#undef parse_error
#undef strcmp
#undef memcmp
#include "../../src/query/path_checks.h"
#undef list_nth

/* PostgreSQL errors and malformed programs cannot return normally. */
typedef size_t Size;
#define ereport(...) wp_record_error()
#define memcmp wp_compare_bytes
/* boolean is a reserved ACSL word. Rename the member only. */
#define boolean boolean_field
/* A nonnull frame is an opaque handle here. Observe only the tag
 * returned by a successful decoder, with no restriction on its kind. */
/*@ axiomatic InputFrameKind {
      logic GqlPropertyScalarKind decoded_kind(bytea *frame);
    }
*/
/*@ requires frame != \null && \valid(s);
    assigns *s \from frame;
    ensures s->kind == decoded_kind(frame);
*/
extern void gql_decode_property_scalar(const bytea *frame, GqlPropertyScalar *s);
#include "../../src/query/property_checks.h"
#undef boolean
#include "../../src/record_checks.h"
#undef memcmp
#undef ereport

/* The two message primitives advance the cursor on successful reads
 * of network-order integers. A truncated message cannot return. */
typedef struct StringInfoData
{
    char *data;
    int len;
    int maxlen;
    int cursor;
} StringInfoData;
/*@ requires \valid(code) && 0 <= code->cursor <= code->len;
    requires \valid_read(code->data+(0..code->len-1));
    requires \separated(code,code->data+(0..code->len-1));
    assigns code->cursor;
    ensures code->cursor == \old(code->cursor)+1 && code->cursor <= code->len;
    ensures \result == (uint8_t)code->data[\old(code->cursor)];
    ensures 0 <= \result <= 255;
*/
extern int pq_getmsgbyte(StringInfo code);
/*@ requires \valid(code) && 0 <= code->cursor <= code->len;
    requires \valid_read(code->data+(0..code->len-1));
    requires \separated(code,code->data+(0..code->len-1));
    requires bytes == 2 || bytes == 4;
    assigns code->cursor;
    ensures code->cursor == \old(code->cursor)+bytes && code->cursor <= code->len;
    ensures bytes == 4 ==> \result == map_word(code->data+\old(code->cursor));
    ensures bytes == 2 ==> 0 <= \result <= 65535;
    ensures bytes == 2 ==> \result == (integer)(uint8_t)code->data[\old(code->cursor)]*256+
                                      (integer)(uint8_t)code->data[\old(code->cursor)+1];
*/
extern unsigned int pq_getmsgint(StringInfo code, int bytes);
typedef struct HeapTupleHeaderData *HeapTupleHeader;
/*@ requires \valid(code) && 0 <= code->cursor <= code->len;
    requires \valid_read(code->data+(0..code->len-1));
    requires \separated(code,code->data+(0..code->len-1));
    requires 0 <= bytes <= code->len-code->cursor;
    assigns code->cursor;
    assigns \result \from code,code->data,code->cursor;
    ensures code->cursor == \old(code->cursor)+bytes;
    ensures \result == code->data+\old(code->cursor);
*/
extern const char *pq_getmsgbytes(StringInfo code, int bytes);
#define invalid_boolean_program() wp_record_error()
#include "../../src/query/property_program.h"
#undef invalid_boolean_program

/* The production macro stringifies these exact type names. A call
 * observes one stable OID per name. gql_type_oid raises ERROR for
 * InvalidOid. No specific ID or equality between IDs is assumed. */
enum
{
    WP_node_value, WP_edge_value, WP_typed_node_value, WP_typed_edge_value,
    WP_path_value, WP_typed_path_value, WP_property_map, WP_property_scalar,
    WP_node_reference, WP_edge_reference
};
/*@ axiomatic CatalogInputs {
      logic integer input_oid(integer name);
      logic integer input_typtype(integer oid);
    }
*/
/*@ assigns \result \from name;
    ensures \result == input_oid(name) && \result != InvalidOid;
*/
extern Oid wp_input_oid(int name);
/*@ assigns \result \from oid;
    ensures \result == input_typtype(oid);
*/
extern char get_typtype(Oid oid);
#define GQL_INPUT_TYPE(name) wp_input_oid(WP_##name)
#define FirstNormalObjectId 16384
#define TYPTYPE_DOMAIN 'd'
enum { UUIDOID = 102, TEXTARRAYOID = 103, UUIDARRAYOID = 104 };
#define ereport(...) wp_record_error()
#define ListCell GqlOrderKey
#define lfirst(c) (c)
#define list_nth wp_projection_at
#define foreach(c,m) for (int c##_index = 0; c##_index < list_length(m) && \
                          (((c) = wp_order_at(m,c##_index)), 1); c##_index++)
#include "../../src/query/input_types.h"
#include "../../src/query/parameter_binding.h"
#include "request_null_view_model.h"
#undef foreach
#undef list_nth
#undef lfirst
#undef ListCell
#undef ereport
#undef GQL_INPUT_TYPE

/* Each immutable projection cell denotes one typed expression. The
 * setting read is arbitrary, as for the RETURN grouping decision. */
/*@ axiomatic SelectGroupingSetting {
      predicate legacy_select_enabled;
    }
*/
/*@ assigns \nothing;
    ensures \result <==> legacy_select_enabled;
*/
extern bool wp_legacy_select(void);
#define gql_legacy_select_grouping wp_legacy_select()
#define ListCell GqlExpr
#define lfirst(c) (c)
#define foreach(c,m) for (int c##_index = 0; c##_index < list_length(m) && \
                          (((c) = wp_projection_at(m,c##_index)), 1); c##_index++)
#include "../../src/query/expression_checks.h"
#undef foreach
#undef lfirst
#undef ListCell
#undef gql_legacy_select_grouping


/* The parser and planner use the same typed constructor item model. */
#define ListCell GqlConstructorItem
#define lfirst(c) (c)
#define strcmp wp_key_cmp
#define foreach(c,m) for (int c##_index = 0; c##_index < list_length(m) && \
                          (((c) = wp_item_at(m,c##_index)), 1); c##_index++)
#include "../../src/query/field_inputs.h"
#undef foreach
#undef strcmp
#undef lfirst
#undef ListCell

/* Use the verified UTF-8 reader for the string assignment contracts. */
#include "utf8_wp.c"
#include "assignment_model.h"

/* The element lists and the heading of each closed record are
 * immutable while the planner selects a field. */
/*@ axiomatic GraphElements {
      logic GqlElementType *declaration_at(List *m, integer i);
    }
*/
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == declaration_at(m,i);
*/
extern GqlElementType *wp_element_at(const List *m, int i);
#define ListCell GqlElementType
#define lfirst(c) (c)
#define foreach(c,m) for (int c##_index = 0; c##_index < list_length(m) && \
                          (((c) = wp_element_at(m,c##_index)), 1); c##_index++)
#include "../../src/query/declaration_fields.h"
#undef foreach
#undef lfirst
#undef ListCell

#include "token_model.h"
#include "table_literal_model.h"
#include "../../src/query/jsonb_comparison.h"

/* Only the resolved natural carrier and readable comparison family are
 * observed. Descriptor construction and SQL carrier inference are external
 * to this local decision, and CASE placeholders never invoke either. */
typedef struct GqlScalarPrimaries GqlScalarPrimaries;
#include "../../src/query/scalar_source.h"
/*@ axiomatic TableOperandType {
      logic integer table_operand_carrier(GqlScalarExpr *expr);
      logic integer table_operand_family(GqlScalarExpr *expr);
    }
*/
/*@ requires \valid_read(&expr->kind) && expr->kind != GQL_SCALAR_CASE_OPERAND;
    assigns \nothing;
    ensures \result == table_operand_carrier(expr);
*/
extern Oid wp_table_operand_carrier(const GqlScalarExpr *expr);
/* The model reads the family from one snapshot. The production
 * descriptor pointer is not compared or kept by this decision. */
extern const GqlValueType wp_table_operand_observation;
/*@ requires \valid_read(&expr->kind) && expr->kind != GQL_SCALAR_CASE_OPERAND;
    requires table_operand_carrier(expr) == JSONBOID;
    assigns \result \from \nothing;
    ensures \result == &wp_table_operand_observation;
    ensures \result->family == table_operand_family(expr);
*/
extern const GqlValueType *wp_table_operand_descriptor(const GqlScalarExpr *expr);
#define scalar_natural_type wp_table_operand_carrier
#define comparison_descriptor wp_table_operand_descriptor
#include "../../src/query/table_operand.h"
#undef comparison_descriptor
#undef scalar_natural_type
#include "equality_operand_model.h"
#include "table_row_type_test_model.h"
#include "zoned_datetime_comparison_view_model.h"
#include "instant_key_model.h"
#include "../../src/query/zoned_comparison_carrier.h"

#include "variant_members_model.h"
#include "descriptor_variant_model.h"
#define lfirst(cell) ((cell)->field)
#include "../../src/query/match_column_refinement.h"
#undef lfirst
#include "projected_field_model.h"
#include "static_summary_model.h"
#include "assignment_check_model.h"
#include "../../src/query/assignment_scan.h"
#include "assignment_leaf_model.h"
#include "assignment_inputs_model.h"
#include "../../src/query/assignment_retry.h"
/* The observer projects away the writable output slots. The actual
 * assign_leaf contract has the same cursor frame and preserves the
 * remaining words when the program and output slots are disjoint. */
/*@ requires \valid_read(tree) && 0 <= n < tree->width && 0 <= status <= 3;
    requires options != \null ==> \valid_read(options+(0..3));
    assigns \result;
    ensures !attempt ==> \result == 0;
    ensures assignment_leaf_cursor_unchanged{Pre,Post}(tree);
    ensures \old(assignment_window(tree)) ==> assignment_leaf_words_unchanged{Pre,Post}(tree);
*/
extern int wp_site_leaf(const AssignmentTree *tree, int n, int tag, int status,
                        bool attempt, bool check_only, const int32 *options);
#define PG_GQL_ASSIGN_SITE_CURSOR_MODEL
#define assign_leaf wp_site_leaf
#define ereport(...) wp_record_error()
#include "../../src/query/assignment_site.h"
#undef ereport
#undef assign_leaf
#undef PG_GQL_ASSIGN_SITE_CURSOR_MODEL
#include "descriptor_children_model.h"

/* The occupied slots determine the first match observed by strcmp. The
 * local precondition relates it to each comparison used by the scan. */
/*@ axiomatic FixedCountLabels {
      logic integer fixed_count_label_position{L}(char **labels, integer count, char *label)
        reads labels[0 .. count - 1];
    }
*/
/* These adapters give the registration scan its own call contracts
 * for the same libc comparison and byte length. */
/*@ requires valid_read_string(a) && valid_read_string(b);
    assigns \nothing;
    ensures \result == key_cmp(a,b);
*/
extern int wp_fixed_count_label_cmp(const char *a, const char *b);

/*@ logic integer wp_fixed_count_label_len{L}(char *label) = strlen(label); */
/*@ requires valid_read_string(label);
    assigns \nothing;
    ensures \result == strlen(label);
*/
extern Size wp_fixed_count_label_len(const char *label);

#define strcmp wp_fixed_count_label_cmp
#define strlen wp_fixed_count_label_len
#include "../../src/query/fixed_count_labels.h"
#undef strlen
#undef strcmp
/* PostgreSQL passes two array entries and the fixed plan to qsort_arg.
 * Capture their typed carrier before WP analyzes the comparison. */
#define GQL_COUNT_SORT_ARG(type) type
#include "../../src/query/fixed_count_groups.h"

#include "property_lookup_model.h"

/* For a valid scalar tree and available stack, the production EXISTS walk
 * reads the tree and returns its observation. The read footprint covers
 * scalar nodes and their referenced result expressions. The staging proof
 * uses that observation and assumes valid descendants and normal return. */
/*@ axiomatic SelectHavingExists {
      predicate select_having_has_exists{L}(GqlScalarExpr *scalar)
        reads { *node | GqlScalarExpr *node; \valid_read(node) },
              { *item | GqlExpr *item; \valid_read(item) };
    }
*/
/*@ requires scalar == \null || \valid_read(scalar);
    assigns \nothing;
    ensures \result <==> select_having_has_exists(scalar);
    ensures scalar == \null ==> !\result;
*/
extern bool wp_select_having_has_exists(const GqlScalarExpr *scalar);
#define scalar_has_exists wp_select_having_has_exists
#include "../../src/query/select_having_stage.h"
#undef scalar_has_exists

/* Verify the parser table and SQL spelling without any host input. */
#include "../../src/query/aggregate_names.h"

/* These call contracts use the existing observations for immutable
 * lists, a closed record and the bytewise comparison. Scope their
 * caller obligations to the heading scan in a focused WP run. */
/*@ requires row == \null || \valid_read(row);
    assigns \nothing;
    ensures \result <==> closed_row(row);
*/
extern bool wp_heading_closed_record(const GqlValueType *row);
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == record_field(m,i);
*/
extern GqlTypeField *wp_heading_field_at(const List *m, int i);
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == projection_at(m,i);
*/
extern GqlExpr *wp_heading_projection_at(const List *m, int i);
/*@ requires valid_read_string(a) && valid_read_string(b);
    assigns \nothing;
    ensures \result == key_cmp(a,b);
*/
extern int wp_heading_cmp(const char *a, const char *b);
#define gql_closed_record wp_heading_closed_record
#define list_nth_cell wp_heading_field_at
#define lfirst(cell) (cell)
#define list_nth wp_heading_projection_at
#define strcmp wp_heading_cmp
#include "../../src/query/return_input_heading.h"
#undef strcmp
#undef list_nth
#undef lfirst
#undef list_nth_cell
#undef gql_closed_record

#include "number_digit_width_model.h"

/* Observe the result of Boolean syntax classification on a well-formed
 * scalar tree, with fixed parsed literals and sufficient stack depth. */
/*@ axiomatic ExtremumBooleanSyntax {
      predicate extremum_boolean_syntax{L}(GqlScalarExpr *scalar)
        reads { *node | GqlScalarExpr *node; \valid_read(node) },
              { *item | GqlExpr *item; \valid_read(item) };
    }
*/
/*@ requires scalar == \null || \valid_read(scalar);
    assigns \nothing;
    ensures \result <==> extremum_boolean_syntax(scalar);
    ensures scalar == \null ==> !\result;
*/
extern bool wp_extremum_boolean_syntax(const GqlScalarExpr *scalar);
#define boolean_result_syntax wp_extremum_boolean_syntax
#include "../../src/query/boolean_extremum.h"
#undef boolean_result_syntax

/* This call observes the planner's same_graph relation. Graph metadata
 * and its names remain fixed while the accumulator is updated. */
/*@ predicate native_reference_graphs_readable{L}(GqlGraphRef *a, GqlGraphRef *b) =
      a == b || a == \null || b == \null ||
      (\valid_read(a) && \valid_read(b) &&
       (a->name != \null && b->name != \null ==>
          valid_read_string(a->name) && valid_read_string(b->name)));
    predicate native_reference_same_graph{L}(GqlGraphRef *a, GqlGraphRef *b) =
      a == b || (a != \null && b != \null && a->name != \null && b->name != \null &&
                 key_cmp(a->name,b->name) == 0);
*/
/*@ requires native_reference_graphs_readable(a,b);
    assigns \nothing;
    ensures \result <==> native_reference_same_graph(a,b);
*/
extern bool wp_native_reference_same_graph(const GqlGraphRef *a, const GqlGraphRef *b);
#define same_graph wp_native_reference_same_graph
#include "../../src/query/native_reference_domain.h"
#undef same_graph
#include "distinct_domain_column_model.h"
#include "completed_exists_count_model.h"
#include "nested_element_join_model.h"

/* PostgreSQL's pointer list is immutable during sort-key binding. Use
 * the existing projection observation for the in-range list read. */
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == projection_at(m,i);
*/
extern GqlExpr *wp_projected_order_item(const List *m, int i);
#define list_nth wp_projected_order_item
#include "../../src/query/projected_order_type.h"
#undef list_nth

/* The fixed pair gate only reads the planner binding and graph fields. */
#include "../../src/query/native_reference_pair.h"

/* Scope these observations to a resolved, immutable projection list.
 * Structural equivalence is evaluated by the existing recursive planner
 * routine, on a well-formed expression tree and with available stack. */
/*@ axiomatic ResultColumnEquivalence {
      predicate result_column_equivalent{L}(GqlExpr *left, GqlExpr *right)
        reads { *item | GqlExpr *item; \valid_read(item) },
              { *node | GqlScalarExpr *node; \valid_read(node) };
    }
*/
/*@ requires \valid_read(left) && \valid_read(right);
    assigns \nothing;
    ensures \result <==> result_column_equivalent(left,right);
*/
extern bool wp_result_column_equivalent(const GqlExpr *left, const GqlExpr *right);
/*@ requires a != \null && b != \null ==> valid_read_string(a) && valid_read_string(b);
    assigns \nothing;
    ensures \result <==> a != \null && b != \null && key_cmp(a,b) == 0;
*/
extern bool wp_result_column_same_name(const char *a, const char *b);
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == projection_at(m,i);
*/
extern GqlExpr *wp_result_column_projection(const List *m, int i);
/*@ requires \false;
    assigns \nothing;
*/
extern void wp_result_column_ambiguous(void);
#define list_nth wp_result_column_projection
#define same_name wp_result_column_same_name
#define equivalent_result_expr wp_result_column_equivalent
#define ereport(...) wp_result_column_ambiguous()
#include "../../src/query/result_column_ordinal.h"
#undef ereport
#undef equivalent_result_expr
#undef same_name
#undef list_nth

/* Use the real indexed lookup and the same immutable projection list
 * and name comparison observations as the result ordinal lookup. */
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == projection_at(m,i);
*/
extern GqlExpr *wp_select_source_projection(const List *m, int i);
/*@ requires a != \null && b != \null ==> valid_read_string(a) && valid_read_string(b);
    assigns \nothing;
    ensures \result <==> a != \null && b != \null && key_cmp(a,b) == 0;
*/
extern bool wp_select_source_same_name(const char *a, const char *b);
#define ListCell GqlExpr
#define lfirst(c) (c)
#define foreach(c,m) for (int c##_index = 0; c##_index < list_length(m) && \
                          (((c) = wp_select_source_projection(m,c##_index)), 1); c##_index++)
#define foreach_current_index(c) (c##_index)
#define same_name wp_select_source_same_name
#include "../../src/query/select_input_column.h"
#undef same_name
#undef foreach_current_index
#undef foreach
#undef lfirst
#undef ListCell

/* Read only the producer's in-range projection entries while filling
 * the caller-allocated binding columns. Sorting happens in the host. */
/*@ requires 0 <= i < type_count(m);
    assigns \result \from m,i;
    ensures \result == projection_at(m,i);
*/
extern GqlExpr *wp_layout_projection(const List *m, int i);
#define ListCell GqlExpr
#define lfirst(c) (c)
#define foreach(c,m) for (int c##_index = 0; c##_index < list_length(m) && \
                          (((c) = wp_layout_projection(m,c##_index)), 1); c##_index++)
#define foreach_current_index(c) (c##_index)
#include "../../src/query/binding_layout_fill.h"
#undef foreach_current_index
#undef foreach
#undef lfirst
#undef ListCell

/* Reuse the proved unit-table constructor and child-record contract.
 * This adapter scopes the binder call obligation to the cache hit. */
/*@ requires (unit_sites(child) || child_site(child)) && material_record(record);
    assigns \nothing;
    ensures \result.record == record && material_record(record);
    ensures \result.table == &wp_value && wp_value.element == &wp_unit;
    ensures wp_value.family == GQL_TYPED_TABLE && !wp_value.open && !wp_value.nullable;
    ensures material_record(&wp_unit) && wp_unit.fields == \null;
    ensures !\result.ordered && !\result.has_preference && \result.preferred == \null;
*/
extern GqlWorkingTypes wp_bind_cached_record(GqlWorkingTypes child, const GqlValueType *record);
#define bind_child_record wp_bind_cached_record
#include "../../src/query/cached_child_input.h"
#undef bind_child_record

/* The unit constructor has the proved unit_sites contract, with its
 * two allocation slots renamed so the later constructor can allocate
 * a separate output row and table. */
extern GqlValueType wp_call_unit_record, wp_call_unit_table;
/*@ assigns wp_call_unit_record, wp_call_unit_table;
    ensures \result.record == &wp_call_unit_record && \result.table == &wp_call_unit_table &&
            wp_call_unit_table.element == \result.record &&
            wp_call_unit_record.family == GQL_TYPED_RECORD && !wp_call_unit_record.nullable &&
            !wp_call_unit_record.open && wp_call_unit_record.fields == \null &&
            wp_call_unit_table.family == GQL_TYPED_TABLE && !wp_call_unit_table.open &&
            !wp_call_unit_table.nullable &&
            !\result.ordered && !\result.has_preference && \result.preferred == \null;
*/
extern GqlWorkingTypes wp_call_unit_working_types(void);
#define gql_unit_working_types wp_call_unit_working_types
#include "../../src/query/call_heading.h"
#undef gql_unit_working_types
#include "../../src/query/for_table_heading.h"
#include "for_table_position_model.h"
