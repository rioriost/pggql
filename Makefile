# SPDX-License-Identifier: MIT

CONTAINER ?= container
IMAGE ?= pggql-dev:pg18
PG_IMAGE ?= docker.io/library/postgres:18.7-bookworm
IMAGE_PG19 ?= pggql-dev:pg19
PG19_IMAGE ?= docker.io/library/postgres:19.0-bookworm
RUNTIME_IMAGE ?= rioriost/pggql:pg18
RUNTIME_IMAGE_PG19 ?= rioriost/pggql:pg19
TEST_BASE_IMAGE ?=
AGE_IMAGE ?= pggql-age:pg18-age1.8.0
NEO4J_IMAGE ?= docker.io/library/neo4j:5.26.33-community
NEO4J_BENCH_IMAGE ?= pggql-neo4j-bench:5.26.33
TX_PGGQL_IMAGE ?= pggql-transaction:pg18
TX_AGE_IMAGE ?= pggql-transaction:pg18-age1.8.0
CPUS ?= 2
MEMORY ?= 2g
BENCH_NODES ?= 8192
BENCH_FANOUT ?= 4096
BENCH_SAMPLES ?= 10
SHORTEST_WIDTH ?= 16
SHORTEST_WARMUP ?= 10
SHORTEST_SAMPLES ?= 30
SHORTEST_BFS ?= auto
SHORTEST_LAYER_EXPAND ?= auto
SHORTEST_DIRECTION ?= out
SHORTEST_BACKGROUND ?= 0
SHORTEST_REACHABLE ?= 0
SHORTEST_AGE_CACHE_PROBE ?= off
SNB_PARAMETERS ?= 8
SNB_WARMUP ?= 2
SNB_SAMPLES ?= 6
SNB_SUITE ?= core
SNB_SCALE ?= 0.1
SNB_PGGQL_EDGE_INDEXES ?= off
LSQB_WARMUP ?= 2
LSQB_SAMPLES ?= 6
LSQB_SCALE ?= 0.1
LSQB_PGGQL_EDGE_INDEXES ?= off
LSQB_PGGQL_PROFILE ?= off
LSQB_PGGQL_JOIN_MODE ?= default
LSQB_PGGQL_WORK_MEM_MB ?=
LSQB_PGGQL_FIXED_LEAF_COUNT ?= auto
PATTERN_WIDTH ?= 16
PATTERN_WARMUP ?= 10
PATTERN_SAMPLES ?= 30
TX_WARMUP ?= 120
TX_SAMPLES ?= 1200
TX_PGGQL_EDGE_INDEXES ?= off

FRAMA_C ?= frama-c
FRAMA_C_MACHDEP ?= x86_64
UNICODE_DATA_DIR ?=

container_test = env CONTAINER="$(CONTAINER)" PG_IMAGE="$(PG_IMAGE)" \
	CPUS="$(CPUS)" MEMORY="$(MEMORY)" TEST_BASE_IMAGE="$(TEST_BASE_IMAGE)" \
	sh tools/run-container-test.sh

# pgxnclient invokes the top-level makefile with PG_CONFIG.
.DEFAULT_GOAL := $(if $(PG_CONFIG),all,help)
.PHONY: all install installcheck clean uninstall
all install installcheck clean uninstall:
	$(MAKE) -f Makefile.pgxs $@

.PHONY: help image image-pg19 runtime-image runtime-image-pg19 test-runtime-image test-base-image dist-pgxn dist-deb test test-pg19 test-formal test-formal-engine test-unicode test-uca test-frama-c bench-expand bench-rls compare-images compare-bench-images compare-smoke bench-shortest bench-shortest-rls bench-snb bench-lsqb bench-analytics bench-patterns bench-transactions psql shell

help:
	@printf '%s\n' \
		'make image  Build the PostgreSQL 18 development image with Apple Container' \
		'make image-pg19  Build the PostgreSQL 19 development image with Apple Container' \
		'make runtime-image  Build the production Docker Hub runtime image for PostgreSQL 18' \
		'make runtime-image-pg19  Build the production Docker Hub runtime image for PostgreSQL 19' \
		'make test-runtime-image  Build and smoke-test both PG18 and PG19 production runtime images' \
		'make dist-pgxn  Build a PGXN-compliant distribution zip archive (pggql-<version>.zip)' \
		'make dist-deb  Build Debian binary packages (.deb) for PostgreSQL 18 and 19' \
		'make test-base-image TEST_BASE_IMAGE=...  Keep a PostgreSQL toolchain image for repeated tests' \
		'make test   Run SQL, isolation, and recovery suites; remove the temporary image unless reusing TEST_BASE_IMAGE' \
		'make test-pg19  Run SQL, isolation, and recovery suites against PostgreSQL 19' \
		'make test-formal  Build the Lean reference specification and examples' \
		'make test-formal-engine  Compare Lean path witnesses with a disposable PostgreSQL engine' \
		'make test-unicode UNICODE_DATA_DIR=...  Check Unicode 16.0/17.0 normalization, case mapping, XID, and digits' \
		'make test-uca UNICODE_DATA_DIR=...  Check ICU root comparison (CLDR 46/Unicode 16 or CLDR 48/Unicode 17)' \
		'make test-frama-c  Check graph storage ACSL contracts with Frama-C WP and Z3' \
		'make bench-expand  Compare indexed and chunk expansion in a disposable container' \
		'make bench-rls  Measure node and edge row security in a disposable container' \
		'make compare-images  Prepare Linux ARM64 Neo4j and Apache AGE images' \
		'make compare-smoke   Check equivalent shortest-path cases in Neo4j and Apache AGE' \
		'make bench-shortest  Compare warm bounded shortest-path latency across all three engines' \
		'make bench-shortest-rls  Measure node and edge RLS cost for fixed-endpoint BFS' \
		'make bench-snb  Compare an LDBC SNB Interactive v1 read subset (SNB_SCALE=0.1, 0.3 or 1)' \
		'make bench-lsqb  Compare an LSQB read subset (LSQB_SCALE=0.1 or example)' \
		'make bench-analytics  Compare BI-style aggregations on the LSQB projection (LSQB_SCALE=0.1 or example)' \
		'make bench-patterns  Compare synthetic read patterns across all three engines' \
		'make bench-transactions  Compare committed graph transactions at 1, 4 and 8 connections' \
		'make psql   Open psql against a disposable, socket-only database' \
		'make shell  Open a shell in the development image (no database started)'

image:
	$(CONTAINER) build --file Containerfile --tag "$(IMAGE)" \
		--build-arg "PG_IMAGE=$(PG_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .

image-pg19:
	$(CONTAINER) build --file Containerfile --tag "$(IMAGE_PG19)" \
		--build-arg "PG_IMAGE=$(PG19_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .

runtime-image:
	$(CONTAINER) build --file Dockerfile --tag "$(RUNTIME_IMAGE)" \
		--build-arg "PG_IMAGE=$(PG_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .

runtime-image-pg19:
	$(CONTAINER) build --file Dockerfile --tag "$(RUNTIME_IMAGE_PG19)" \
		--build-arg "PG_IMAGE=$(PG19_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .

test-runtime-image: runtime-image runtime-image-pg19
	CONTAINER="$(CONTAINER)" CPUS="$(CPUS)" MEMORY="$(MEMORY)" \
		sh tools/test-runtime-image.sh "$(RUNTIME_IMAGE)"
	CONTAINER="$(CONTAINER)" CPUS="$(CPUS)" MEMORY="$(MEMORY)" \
		sh tools/test-runtime-image.sh "$(RUNTIME_IMAGE_PG19)"

test-base-image:
	CONTAINER="$(CONTAINER)" PG_IMAGE="$(PG_IMAGE)" \
		sh tools/build-test-base-image.sh "$(TEST_BASE_IMAGE)"

dist-pgxn:
	sh tools/build-pgxn-archive.sh

dist-deb:
	CONTAINER="$(CONTAINER)" PG_IMAGE="$(PG_IMAGE)" sh tools/build-deb-package.sh 18
	CONTAINER="$(CONTAINER)" PG_IMAGE="$(PG19_IMAGE)" sh tools/build-deb-package.sh 19

test:
	$(container_test)

test-pg19:
	env CONTAINER="$(CONTAINER)" PG_IMAGE="$(PG19_IMAGE)" \
		CPUS="$(CPUS)" MEMORY="$(MEMORY)" TEST_BASE_IMAGE="$(TEST_BASE_IMAGE)" \
		sh tools/run-container-test.sh

test-formal:
	cd formal && lake build --wfail
	cd formal && python3 -B check_pair_ranks.py
	cd formal && python3 -B check_count_domain.py
	cd formal && python3 -B check_count_publication.py
	@set -eu; out=$$(mktemp -d); trap 'rm -rf "$$out"' EXIT; \
		cd formal; python3 audit.py "$$out"; python3 -B check_proofs.py "$$out"

test-formal-engine: test-formal
	@set -eu; out=$$(mktemp -d); trap 'rm -rf "$$out"' EXIT; \
		(cd formal && lake env lean --run PggqlFormalTests.lean) > "$$out/lean.sql"; \
		$(container_test) psql -X -q -v ON_ERROR_STOP=1 < "$$out/lean.sql" 2> "$$out/pg.log" || \
			{ cat "$$out/pg.log" >&2; exit 1; }; \
		python3 formal/check_sql.py "$$out/lean.sql" --log "$$out/pg.log"

test-unicode:
	@test -n "$(UNICODE_DATA_DIR)" || { echo 'Set UNICODE_DATA_DIR to the Unicode 16.0 (PG18) or 17.0 (PG19) UCD directory.' >&2; exit 1; }
	python3 tools/gen-unicode-xid.py --check < "$(UNICODE_DATA_DIR)/DerivedCoreProperties.txt"
	python3 test/unicode/normalization.py $(if $(filter 1,$(ALL_XID)),--all-xid) "$(UNICODE_DATA_DIR)" \
		$(container_test) psql -X -qAt -v ON_ERROR_STOP=1

test-uca:
	@test -n "$(UNICODE_DATA_DIR)" || { echo 'Set UNICODE_DATA_DIR to the CLDR 46 and Unicode 16.0 corpus directory.' >&2; exit 1; }
	PYTHONDONTWRITEBYTECODE=1 python3 test/unicode/collation.py "$(UNICODE_DATA_DIR)" \
		$(container_test) psql -X -qAt -v ON_ERROR_STOP=1

test-frama-c:
	@python3 -B formal/frama-c/coverage.py --wp-fingerprint
	"$(FRAMA_C)" -machdep "$(FRAMA_C_MACHDEP)" -wp -wp-rte \
		-wp-fct gql_identifier_too_long,gql_identifier_has_forbidden_chars,gql_forbidden_category \
		-wp-fct put_varint,get_varint,pggql_client_condition,pggql_client_status \
		-wp-fct gql_is_numeric_family,gql_common_family,gql_carrier_family,gql_combined_carrier \
		-wp-fct property_map_header_size,map_uint32,map_write_uint32,map_count,map_entry \
		-wp-fct map_entry_is_null,property_byte_order,gql_property_is_numeric \
		-wp-fct pack_id,read_id,gql_element_reference_view,gql_compare_element_references,gql_write_element_reference \
		-wp-fct packed_size,pack_value,read_value \
		-wp-fct scalar_bool_payload,scalar_int_payload,scalar_finite_bits,request_null_payload,write_request_null \
		-wp-fct exact_scalar_digit,exact_digit_end,valid_exact_scalar \
		-wp-fct utf8_character_span,utf8_position_advance,utf8_prefix_bytes,utf8_previous_offset,utf8_trim_offset,utf8_char_in_trim_set \
		-wp-fct gql_byte_cast_count,gql_byte_window \
		-wp-fct valid_character_dimensions,character_length_matches,character_adjustment,character_spaces,character_suffix_fits \
		-wp-fct gql_selector_path_limit,gql_is_group_member_kind,gql_is_path_metadata,gql_is_path_members \
		-wp-fct gql_is_path_projection,gql_is_hydrated_projection,gql_is_path_group \
		-wp-fct gql_is_vertical_aggregate,gql_is_deferred_horizontal,gql_projection_input,gql_has_page,gql_page_result_at,gql_finish_page \
		-wp-fct gql_type_base,family_order,gql_simple_descriptor,gql_numeric_descriptor \
		-wp-fct init_value_type,gql_record_type,gql_reference_type,gql_graph_type \
		-wp-fct gql_value_type,gql_numeric_type,gql_null_static_type,gql_type_field,gql_binding_table_type \
		-wp-fct gql_combine_predicates,gql_iteration_filter \
		-wp-fct gql_is_truth_test,gql_scalar_tail,gql_streams_paths,gql_has_path_selection \
		-wp-fct gql_path_requires_distinct_edges,gql_bounded_unrestricted_walk,gql_shortest_bfs_selection \
		-wp-fct next_property_index,property_type_matches,property_shape_matches \
		-wp-fct compare_type_labels,same_type_labels,endpoint_types_overlap,node_type_matches_labels,contains_type_labels,gql_is_open_graph_ddl_sequence,check_node_implication,endpoint_covers,edge_endpoints_match,edge_admits \
		-wp-fct gql_segmented_path,gql_typed_endpoint \
		-wp-fct gql_closed_record,gql_material_row,gql_unit_child_input,gql_returns_working_table,gql_catalog_statement \
		-wp-fct gql_same_working_sites,gql_linear_inputs_match,gql_linear_outputs_match,returns_input_heading \
		-wp-fct gql_composite_outputs_match,gql_linear_table_matches,gql_linear_omissions_match \
		-wp-fct gql_start_linear,gql_finish_linear,gql_linear_sites_match,gql_match_result_at,gql_declare_matches \
		-wp-fct gql_effective_columns,gql_default_input,gql_default_output,gql_omitted_type \
		-wp-fct gql_field_midpoint,gql_field_narrow,gql_record_merge_step,gql_amended_nullable,gql_implicit_input,gql_implicit_output,gql_empty_result \
		-wp-fct gql_nullability_aligned,gql_reference_compatible,gql_list_is_open,gql_list_join_max,gql_list_bound_order,gql_list_keep \
		-wp-fct gql_offset_pair,gql_session_offset_valid \
		-wp-fct gql_capture_width,gql_capture_arg \
		-wp-fct gql_declare_result,gql_result_matches,gql_push_evaluation \
		-wp-fct gql_current_outcome,gql_push_frame,gql_is_top_frame,gql_program_can_publish,gql_restore_evaluation,gql_pop_frame,gql_current_plan,gql_set_current_plan \
		-wp-fct gql_init_request,gql_copy_outcome,gql_take_catalog_bridge,gql_keep_first_warning,gql_complete_request,gql_fits_session_decimal \
		-wp-fct gql_amend_distinct_groups,gql_grouping_name,gql_visible_binding_name,gql_merge_sort_family,gql_nulls_first,gql_order_int64,gql_sort_slot,gql_page_start,gql_page_size,gql_exists_threshold,gql_page_full \
		-wp-fct implicit_call_fixed_inputs,call_result_name_conflicts,call_heading,for_table_heading,for_table_columns_fit,emit_for_table_position \
		-wp-fct needs_quoted_escape,quoted_short_escape,unicode_escape_width,unicode_escape_step,unicode_escape_scalar \
		-wp-fct xid_position,xid_accept_position,ascii_identifier_byte,ascii_separator_byte,bidi_control,newline_byte,keyword_upper_byte \
		-wp-fct digit,integer_digit,integer_base,number_digit_width \
		-wp-fct starts_full_tilde_edge,starts_simplified_path,starts_edge,starts_quantifier \
		-wp-fct wrappers_count_toward_nesting,capturable_additive_leaf,bare_quoted_literal,supports_typed_write \
		-wp-fct supports_typed_group_read,supports_typed_group_results,is_group_list,deferred_element_result \
		-wp-fct can_stage_fixed_predicates,can_compile_scalar_probe,defer_input_aggregate,gql_observable_sort_key,gql_terminal_sort_aggregate,gql_independent_sort_aggregate,match_clause_index \
		-wp-fct is_standalone_return,request_reference_diagnostics,supported_numeric_type,datetime_arithmetic_type \
		-wp-fct closed_numeric_carrier,is_choice,conditional_result_child,shareable_exists_scalar_operator,exists_computed_filter_operand \
		-wp-fct bare_exists_test,unary_exists_guard,has_label_filter,reverse_edge_direction \
		-wp-fct expr_is_element_identity,scalar_is_arithmetic,arithmetic_has_recursive_left,captured_product \
		-wp-fct unparenthesized_concat,untyped_null_literal,can_buffer_read_pages,scalar_boolean_test \
		-wp-fct untyped_property,expression_scope,boolean_program_identity,boolean_program_string_slice \
		-wp-fct boolean_program_row_property,boolean_program_property,boolean_program_json_property_ref \
		-wp-fct boolean_program_json_property,boolean_program_identity_test \
		-wp-fct unparenthesized_arithmetic,boolean_product_link,captured_primary_has_sign \
		-wp-fct captured_primary_input,boolean_program_normalized \
		-wp-fct boolean_program_string_unary,boolean_program_predicate,valid_assignment_component,assignment_read_component,assignment_options_valid \
		-wp-fct gql_distinct_domains_compatible,gql_boolean_order,gql_order_truth,gql_negate_truth,gql_xor_truth,gql_binary_truth,gql_truth_result \
		-wp-fct row_scalar_has_inputs,request_exact_avg,empty_distinct_select,checked_scalar_order,gql_distinct_constructor \
		-wp-fct emit_unframed_distinct_domain \
		-wp-fct window_has_page_error,result_uses_binding_aliases,select_last_property,first_distinct_key \
		-wp-fct compound_group_members,compound_group_broadcasts,unit_extremum_operand,exists_simple_filter_key,select_after_having \
		-wp-fct exists_source_label_slot,exists_source_arithmetic_slot,path_terms,wide_fixed_chain \
		-wp-fct needs_deferred_property_cast,request_dispatch_owner,graph_id_equality_arg,mutation_has_unique_match \
		-wp-fct set_function_can_eliminate_null,regular_local_path,regular_path_pair,insert_element_properties \
		-wp-fct bare_scalar_literal \
		-wp-fct binding_uses_property_map,staged_result_scalar,term_local_binding,stage_match_predicate \
		-wp-fct program_inputs_fit,fixed_node_product_fields,fixed_outer_binding,exists_probe_uses_literal_slots \
		-wp-fct is_outer_aggregate,gql_unit_return_policy,any_select_binding \
		-wp-fct scalar_type_sqlstate,predicate_accepts_union,support_is_ident_char,insert_stage_natts \
		-wp-fct numeric_token,name_token,string_token,non_delimiter_token \
		-wp-fct quoted_sequence_delimiter,comparison_token,has_parsed_label_filter,element_predicate_operand,is_value_expression_primary \
		-wp-fct scalar_predicate_context,scalar_projection_context,scalar_result_context,scalar_result_allows_exists \
		-wp-fct gql_keep_sort_binding,terminal_sort_aggregate_syntax,input_sort_aggregate_syntax,wide_filter_syntax,exists_scalar_arithmetic_source \
		-wp-fct gql_record_fields_fit,scalar_precedence,starts_tilde_match_edge,starts_full_edge,starts_match_edge \
		-wp-fct binding_sqlstate,match_overlap_sqlstate,exists_pattern_name,boolean_program_scalar_test \
		-wp-fct path_operand_graph,mutation_witness_projection,complete_distinct_match,exists_row_guard \
		-wp-fct format_completed_exists_count \
		-wp-fct gql_status_count,gql_condition_index,lookup_status_description,gql_status_description \
		-wp-fct lookup_property_type,lookup_property_sql_type,valid_label_name,graph_table_requires_select \
		-wp-fct result_page_full,accept_result_row,projection_collation,check_path_state_bound,path_state_limit_exceeded,table_projection_skip_metadata \
		-wp-fct charge_states,charge_paths,qualifies_length,match_cut,request_dispatch_plan,gql_claim_catalog_request \
		-wp-fct gql_record_request_warning,record_request_completion \
		-wp-fct starts_simplified_factor,pattern_has_quantifier \
		-wp-fct wide_scalar_arm_syntax \
		-wp-fct gql_count_prefix,gql_count_product,gql_average_correction,average_step_count,numeric_quotient_remainder,average_accumulate_parts,average_store_parts,average_finish_scale,divide_at_scale,average_align_split,average_split_dividend,average_finish_parts,average_result_scale,average_try_ordinary_division,average_final_result,full_character_domain,character_order,numeric_precision,precision_units \
		-wp-fct gql_rank_precedes,gql_rank_cycle_member,gql_first_rank_member,gql_accumulate_pair_ranks,gql_build_pair_ranks,gql_place_rank_slot,gql_place_ranked_types,gql_compact_rank_candidates,gql_union_vote \
		-wp-fct return_record,bind_child_record,amended_row_types,gql_page_inputs,gql_ungrouped_item,bind_cached_child_input \
		-wp-fct gql_amend_record_type,select_record_fields,gql_filter_record_type,gql_working_table,gql_without_columns \
		-wp-fct label_order,field_order,binding_column_order,binding_lookup_cmp,find_binding_column,cached_input_column,public_match_column_count,compare_labels,gql_closed_field_type,gql_disjoint_record_types,check_record_width,gql_root_input,gql_unit_working_types,gql_list_type \
		-wp-fct union_anchor,gql_type_component,combine_lengths,assignment_step,list_type_check,numeric_precedence_step \
		-wp-fct compare_int,decimal_precision_units,binary_precision_units \
		-wp-fct valid_decimal_dimensions,general_decimal_precision,floating_precision,floating_scale \
		-wp-fct gql_edge_record_kind,gql_directed_record_layout,gql_incarnation_record_layout,gql_stored_record_kind \
		-wp-fct same_binding_name,plain_property_order,same_property_order,is_result_alias_name,find_result_column \
		-wp-fct is_result_alias,gql_page_site,page_sites,aggregate_result_type,gql_aggregate_name,boolean_extremum \
		-wp-fct static_exact_scale,program_conditional_result_type,needs_choice_frame,zoned_input_column \
		-wp-fct projected_exact_column,image_graph,typed_image,has_return_aggregate \
		-wp-fct gql_projected_field_type,direct_projection_binding_type \
		-wp-fct refine_match_column,copy_nullable_match_field \
		-wp-fct emit_nested_witness_id,emit_nested_element_join \
		-wp-fct fixed_scalar_count,exists_label_value_count,label_probe_slot,fixed_selector_limit \
		-wp-fct fixed_has_path_ranking,check_row_bound \
		-wp-fct has_node_filter,has_edge_filter,conditional_operand,needs_dedicated_group_witness \
		-wp-fct extended_predicate_test,test_needs_deferred_cast,needs_fixed_result_fields,page_bound \
		-wp-fct resolved_order_key,result_inputs_require_property_checks,exists_ambient_pattern_end,has_checked_order_key \
		-wp-fct projected_aggregate_keys,ordered_result_item,separate_sort_occurrences,has_collection_member,bind_projected_order_type \
		-wp-fct numeric_alternatives,tagged_assignment_choice,framed_column_item,constructor_matches_shape \
		-wp-fct assignment_word,property_is_numeric \
		-wp-fct assignment_site_count,assignment_branch_status \
		-wp-fct assign_site,assignment_scan_components \
		-wp-fct assignment_take,assignment_leaf_header_valid \
		-wp-fct assignment_input_shape,assignment_read_inputs,assignment_set_output_slots \
		-wp-fct monadic_sign,character_result,source_row_lookup,source_column_row \
		-wp-fct set_matched_reference,keyed_deferred_element_result,same_single_label \
		-wp-fct source_column_descriptor,source_projection,select_input_column,fill_binding_layout \
		-wp-fct comparison_view_kind,emit_zoned_datetime_comparison_view \
		-wp-fct emit_instant_key,emit_zoned_time_comparison_view \
		-wp-fct static_scalar_source,numeric_source_column \
		-wp-fct conditional_natural_type \
		-wp-fct bind_value,validate_query_graph_storage \
		-wp-fct scalar_child_use,scalar_json_float_choice,two_valued_predicate,group_parent_levels \
		-wp-fct wide_page_sequence,wide_fixed_query_pages \
		-wp-fct first_frame_column,list_frame_start,has_optional_frame,term_ancestor_binding \
		-wp-fct packed_ambient_origin,packed_program_binding,inline_scope_owner,projection_origin \
		-wp-fct record_name_span,record_exists_scalar_literal,capturable_additive_case_leaf,ascii_concat_literal \
		-wp-fct foldable_decimal_digits,term_is_locally_restricted,exists_shorthand_needs_result,use_unit_return_aggregates \
		-wp-fct apply_unit_return_grouping \
		-wp-fct complete_fixed_match_stages,fixed_scalar_order,allows_open_set_input,can_outline_exists \
		-wp-fct concat_chain_captured,same_exists_operand,same_exists_source_span,local_modes_need_node_ids \
		-wp-fct count_walk_mode_ranges,multiply_walk_states,regular_id_prefix,regular_witness_history \
		-wp-fct unique_split_component,has_wide_fixed_match,same_capture_span \
		-wp-fct require_string_operand,require_numeric_operand,check_property_string,property_scalar_boolean \
		-wp-fct property_scalar_characters,same_boolean_string_bytes,checked_additive_operator,read_boolean_end \
		-wp-fct read_arithmetic_steps,read_boolean_sign,read_boolean_term_sign,sql_case_run \
		-wp-fct select_first_distinct,binding_token_matches,read_boolean_constant,read_boolean_property_key \
		-wp-fct gql_compare_property_strings,check_comparison_end,count_filter,check_legacy_filter_limit \
		-wp-fct gql_jsonb_comparison,emit_scalar_equality_operand,emit_table_row_type_test,zoned_comparison_carrier \
		-wp-fct count_scalar_expr,merge_object_family,set_type_bounds \
		-wp-fct path_column,element_image_family,typed_element_type,value_is_framed_string \
		-wp-fct element_reference_type,scalar_type_family,check_scalar_comparison_types,check_open_reference_comparison,add_native_reference_domain,native_reference_pair,scalar_operand_is_table \
		-wp-fct bind_typed_null_parameter \
		-wp-fct gql_request_null_view \
		-wp-fct check_string_operand,boolean_program_reference_type,boolean_program_reference,boolean_program_constant \
		-wp-fct exists_fixed_field_type,framed_constructor,variant_order_layout,projected_order_frame \
		-wp-fct typed_element_result,distinct_image_key,has_image_distinct,has_typed_element_order \
		-wp-fct set_character_bounds,constructor_item_order,table_field_family,compare_binding_names \
		-wp-fct check_string_suffix,bounded_string_prefix,closed_graph_field,closed_write_field \
		-wp-fct pack_string_result,assign_string,assign_bytes,decode_property_string \
		-wp-fct mark_fixed_scalar_where,append_subpath_filter,next_binding_pattern,binding_in_pattern_range \
		-wp-fct binding_in_pattern,binding_in_clause \
		-wp-fct keyword,path_mode_token,starts_page_clause,starts_primitive_data_modifying_statement \
		-wp-fct allows_successive_match_pages,starts_session_command,starts_linear_query,starts_graph_ddl \
		-wp-fct type_label_keyword,type_implication,starts_type_labels,name_followed_by \
		-wp-fct regular_function_token,expect_token,expect_keyword,consume_logical_not \
		-wp-fct accept_path_prefix_noun,parse_optional_match_prefix,scan_labeled_keyword \
		-wp-fct copy_nullable_descriptor,table_literal_field,nullable_union_members,gql_type_variant \
		-wp-fct static_reference_compatible,summarize_static_types \
		-wp-fct assignment_check_status \
		-wp-fct assign_leaf \
		-wp-fct assignment_child_visit,assignment_child_status,assignment_first_diagnostic \
		-wp-fct compare_descriptor_children,compare_descriptor_field \
		-wp-fct fast_native_edge_label,fast_native_edge_endpoints \
		-wp-fct register_fixed_count_label,fast_native_node_header,compare_leaf_anchor_items,compare_leaf_group_results \
		-wp-fct compare_map_names,valid_map_name,map_value_by_name,gql_property_scalar_by_name_view \
		-wp-fct graphid_check \
		-wp-fct pg_gql_graphid_in,pg_gql_graphid_recv,pg_gql_graphid_from_bigint \
		-rte-no-pointer-call -wp-prover z3 -wp-timeout 90 -wp-par 2 -wp-cache none \
		formal/frama-c/adjacency_varint_wp.c formal/frama-c/client_wp.c formal/frama-c/status_wp.c formal/frama-c/numeric_lexeme_wp.c formal/frama-c/labels_wp.c formal/frama-c/query_wp.c formal/frama-c/native_edge_wp.c formal/frama-c/graphid_wp.c formal/frama-c/record_value_wp.c \
		-then -report-classify -report-unclassified-unknown ERROR
	@python3 -B formal/frama-c/coverage.py --wp-fingerprint

bench-expand bench-rls: image
	$(CONTAINER) run --rm --cpus "$(CPUS)" --memory "$(MEMORY)" "$(IMAGE)" \
		sh tools/test-container.sh psql -X -q --csv -v ON_ERROR_STOP=1 \
		-v nodes="$(BENCH_NODES)" -v fanout="$(BENCH_FANOUT)" -v samples="$(BENCH_SAMPLES)" \
		-f tools/$@.sql

compare-images:
	$(CONTAINER) build --file tools/Containerfile.age --platform linux/arm64 --tag "$(AGE_IMAGE)" \
		--build-arg "PG_IMAGE=$(PG_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .
	$(CONTAINER) image pull --platform linux/arm64 "$(NEO4J_IMAGE)"

compare-smoke: compare-images
	$(CONTAINER) run --rm --network none --platform linux/arm64 --interactive --cpus "$(CPUS)" --memory "$(MEMORY)" \
		"$(AGE_IMAGE)" sh tools/test-container.sh psql -X -qAt -v ON_ERROR_STOP=1 < tools/compare-age.sql
	$(CONTAINER) run --rm --network none --platform linux/arm64 --interactive --cpus "$(CPUS)" --memory "$(MEMORY)" \
		--user neo4j --entrypoint /bin/bash "$(NEO4J_IMAGE)" -s < tools/compare-neo4j.sh

compare-bench-images: image compare-images
	$(CONTAINER) build --file tools/Containerfile.neo4j-bench --platform linux/arm64 --tag "$(NEO4J_BENCH_IMAGE)" \
		--build-arg "NEO4J_IMAGE=$(NEO4J_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .

bench-shortest: compare-bench-images
	CONTAINER="$(CONTAINER)" SHORTEST_BFS="$(SHORTEST_BFS)" SHORTEST_BACKGROUND="$(SHORTEST_BACKGROUND)" \
		SHORTEST_REACHABLE="$(SHORTEST_REACHABLE)" \
		SHORTEST_AGE_CACHE_PROBE="$(SHORTEST_AGE_CACHE_PROBE)" SHORTEST_LAYER_EXPAND="$(SHORTEST_LAYER_EXPAND)" \
		sh tools/bench-shortest.sh compare "$(IMAGE)" "$(CPUS)" "$(MEMORY)" \
		"$(SHORTEST_WIDTH)" "$(SHORTEST_WARMUP)" "$(SHORTEST_SAMPLES)" "$(AGE_IMAGE)" "$(NEO4J_BENCH_IMAGE)"

bench-snb: compare-bench-images
	CONTAINER="$(CONTAINER)" python3 tools/bench-snb.py "$(IMAGE)" "$(AGE_IMAGE)" "$(NEO4J_BENCH_IMAGE)" \
		"$(CPUS)" "$(MEMORY)" --suite "$(SNB_SUITE)" --scale "$(SNB_SCALE)" \
		--pggql-edge-indexes "$(SNB_PGGQL_EDGE_INDEXES)" \
		--parameters "$(SNB_PARAMETERS)" --warmup "$(SNB_WARMUP)" --samples "$(SNB_SAMPLES)"

bench-lsqb bench-analytics: compare-bench-images
	CONTAINER="$(CONTAINER)" python3 tools/bench-lsqb.py "$(IMAGE)" "$(AGE_IMAGE)" "$(NEO4J_BENCH_IMAGE)" \
		--suite "$(if $(filter bench-analytics,$@),analytics,lsqb)" \
		"$(CPUS)" "$(MEMORY)" --scale "$(LSQB_SCALE)" --warmup "$(LSQB_WARMUP)" \
		--pggql-edge-indexes "$(LSQB_PGGQL_EDGE_INDEXES)" \
		--samples "$(LSQB_SAMPLES)" --pggql-profile "$(LSQB_PGGQL_PROFILE)" \
		--pggql-fixed-leaf-count "$(LSQB_PGGQL_FIXED_LEAF_COUNT)" \
		--pggql-join-mode "$(LSQB_PGGQL_JOIN_MODE)"$(if $(LSQB_PGGQL_WORK_MEM_MB), \
		--pggql-work-mem-mb "$(LSQB_PGGQL_WORK_MEM_MB)")

bench-patterns: compare-bench-images
	CONTAINER="$(CONTAINER)" python3 tools/bench-patterns.py "$(IMAGE)" "$(AGE_IMAGE)" "$(NEO4J_BENCH_IMAGE)" \
		"$(CPUS)" "$(MEMORY)" --width "$(PATTERN_WIDTH)" \
		--warmup "$(PATTERN_WARMUP)" --samples "$(PATTERN_SAMPLES)"

bench-transactions: image compare-images
	$(CONTAINER) build --file tools/Containerfile.pg-bench --platform linux/arm64 --tag "$(TX_PGGQL_IMAGE)" \
		--build-arg "ENGINE_IMAGE=$(IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .
	$(CONTAINER) build --file tools/Containerfile.pg-bench --platform linux/arm64 --tag "$(TX_AGE_IMAGE)" \
		--build-arg "ENGINE_IMAGE=$(AGE_IMAGE)" --cpus "$(CPUS)" --memory "$(MEMORY)" .
	CONTAINER="$(CONTAINER)" python3 tools/bench-transactions.py "$(TX_PGGQL_IMAGE)" "$(TX_AGE_IMAGE)" "$(NEO4J_IMAGE)" \
		"$(CPUS)" "$(MEMORY)" --warmup "$(TX_WARMUP)" --samples "$(TX_SAMPLES)" \
		--pggql-edge-indexes "$(TX_PGGQL_EDGE_INDEXES)"

bench-shortest-rls: image
	CONTAINER="$(CONTAINER)" SHORTEST_DIRECTION="$(SHORTEST_DIRECTION)" SHORTEST_BACKGROUND="$(SHORTEST_BACKGROUND)" \
		SHORTEST_REACHABLE="$(SHORTEST_REACHABLE)" \
		sh tools/bench-shortest.sh rls "$(IMAGE)" "$(CPUS)" "$(MEMORY)" \
		"$(SHORTEST_WIDTH)" "$(SHORTEST_WARMUP)" "$(SHORTEST_SAMPLES)"

psql: image
	$(CONTAINER) run --rm --cpus "$(CPUS)" --memory "$(MEMORY)" \
		--interactive --tty "$(IMAGE)" sh tools/test-container.sh psql -X

shell: image
	$(CONTAINER) run --rm --cpus "$(CPUS)" --memory "$(MEMORY)" \
		--interactive --tty "$(IMAGE)" bash
