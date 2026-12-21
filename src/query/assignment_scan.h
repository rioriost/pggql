/* SPDX-License-Identifier: MIT */

#ifndef PG_GQL_ASSIGNMENT_SCAN_H
#define PG_GQL_ASSIGNMENT_SCAN_H

typedef struct GqlAssignmentTrial
{
	Numeric		exact;
	int			failure;
	bytea	   *result;
} GqlAssignmentTrial;

/* A visit can cache the original numeric value and remember a failure.
 * Its acceptance and returned frame are observations of conversion. */
// codeql[cpp/commented-out-code]
/*@ axiomatic AssignmentScan {
      logic integer wp_assignment_scan_index;
      predicate assignment_candidate_accepted(bytea *frame, GqlPropertyScalar *value,
          integer family, integer kind, integer lower, integer upper, integer check_only);
      logic bytea *assignment_candidate_frame(bytea *frame, GqlPropertyScalar *value,
          integer family, integer kind, integer lower, integer upper, integer check_only);
    }
    predicate assignment_candidate_accepted_at{L}(bytea *frame, GqlPropertyScalar *value,
        int32_t *words, integer check_only) =
        assignment_candidate_accepted(frame,value,(uint32)words[0],(GqlBoundKind)words[1],
                                      words[2],words[3],check_only);
    logic bytea *assignment_candidate_frame_at{L}(bytea *frame, GqlPropertyScalar *value,
        int32_t *words, integer check_only) =
        assignment_candidate_frame(frame,value,(uint32)words[0],(GqlBoundKind)words[1],
                                   words[2],words[3],check_only);
*/
/*@ requires frame != \null && \valid_read(value) && \valid(trial);
    requires assignment_component_words(words) && assignment_encoded_component_fits(words);
    requires \separated(value,trial,words+(0..3));
    assigns trial->failure;
    assigns trial->exact,trial->result \from frame,value,words[0..3],*trial,check_only,
                                            { *p | char *p; \valid_read(p) };
    ensures \result <==> assignment_candidate_accepted_at(frame,value,words,check_only);
    ensures \result ==> trial->result != \null &&
        trial->result == assignment_candidate_frame_at(frame,value,words,check_only);
*/
static bool assignment_try_component(bytea *frame, const GqlPropertyScalar *value,
									  const int32_t *words, GqlAssignmentTrial *trial, bool check_only);

//@ ghost int wp_assignment_stopped_at;
// codeql[cpp/commented-out-code]
/*@ requires frame != \null && \valid_read(value) && \valid(error); // @{
    requires 0 <= count && count % 4 == 0 && \valid_read(items+(0..count-1)); // @{
    requires \separated(value,error,items+(0..count-1)); // @{
    requires \forall integer k; 0 <= k < count / 4 ==>
             assignment_encoded_component_fits(items+4*k); // @{
    assigns *error,wp_assignment_stopped_at; // @{
    assigns \result \from frame,value,items,count,check_only,{ *p | char *p; \valid_read(p) }; // @{
    ensures \result == \null ==> wp_assignment_stopped_at == count / 4 && *error != 0; // @{
    ensures \result != \null ==> 0 <= wp_assignment_stopped_at < count / 4; // @{
    ensures \result != \null ==> *error == \old(*error); // @{
    ensures \result != \null ==>
         assignment_candidate_accepted_at(frame,value,items+4*wp_assignment_stopped_at,check_only) &&
         \result == assignment_candidate_frame_at(frame,value,items+4*wp_assignment_stopped_at,check_only); // @{
    ensures 0 <= wp_assignment_scan_index < wp_assignment_stopped_at ==>
         !assignment_candidate_accepted_at(frame,value,items+4*wp_assignment_scan_index,check_only); // @{
*/
static inline bytea *
assignment_scan_components(bytea *frame, const GqlPropertyScalar *value,
						   const int32_t *items, int count, int *error, bool check_only)
{
	GqlAssignmentTrial trial = {0};
	int			components = count / 4;

	/*@ loop invariant 0 <= i <= components;
	    loop invariant 0 <= wp_assignment_scan_index < i ==>
	         !assignment_candidate_accepted_at(frame,value,items+4*wp_assignment_scan_index,check_only);
	    loop assigns i,trial;
	    loop variant components - i;
	*/
	for (int i = 0; i < components; i++)
	{
		const int32_t *words = items + 4 * i;

		if (assignment_try_component(frame, value, words, &trial, check_only))
		{
			//@ ghost wp_assignment_stopped_at = i;
			return trial.result;
		}
	}
	//@ ghost wp_assignment_stopped_at = components;
	*error = trial.failure ? trial.failure : GQL_STATUS_INVALID_VALUE_TYPE;
	return NULL;
}

#endif
