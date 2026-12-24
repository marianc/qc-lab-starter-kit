import apiClient from './apiClient';
import type { 
  TestDto, 
  CreateTestDto, 
  UpdateTestDto, 
  ReorderTestDto,
  TestEquipmentDto,
  UpdateTestEquipmentsDto,
  TestReagentDto,
  UpdateTestReagentsDto,
  ValueTypeDto,
  TestStructureTypeDto
} from '../types/test';
import type { CrmValueItemDto } from '../types/measurement';
import type { IdDto, ToggleObsoleteDto } from '../types/models';

function adaptTestFromApi(test: any): TestDto {
  return test;
}

function adaptTestForApi(dto: any): any {
  if (dto && dto.enums && Array.isArray(dto.enums)) {
    dto.enums = dto.enums.map((e: any) => typeof e === 'string' ? e : e.name);
  }
  return dto;
}

const testsService = {
  async getAllTests(): Promise<TestDto[]> {
    const response = await apiClient.get<TestDto[]>('api/tests');
    return (response.data || []).map(adaptTestFromApi);
  },

  async getAllValueTypes(): Promise<ValueTypeDto[]> {
    const response = await apiClient.get<ValueTypeDto[]>('api/value_types');
    return response.data;
  },

  async getAllTestStructureTypes(): Promise<TestStructureTypeDto[]> {
    const response = await apiClient.get<TestStructureTypeDto[]>('api/test_structure_types');
    return response.data;
  },

  async getTest(id: number): Promise<TestDto> {
    const response = await apiClient.get<TestDto>(`api/tests/${id}`);
    return adaptTestFromApi(response.data);
  },

  async createTest(dto: CreateTestDto): Promise<IdDto> {
    const payload = adaptTestForApi(dto);
    const response = await apiClient.post<IdDto>('api/tests', payload);
    return response.data;
  },

  async updateTest(id: number, dto: UpdateTestDto): Promise<void> {
    const payload = adaptTestForApi(dto);
    await apiClient.put(`api/tests/${id}`, payload);
  },

  async toggleObsolete(id: number, dto: ToggleObsoleteDto): Promise<void> {
    await apiClient.put(`api/tests/${id}/toggle_obsolete`, dto);
  },

  async reorderTests(dto: ReorderTestDto[]): Promise<void> {
    await apiClient.put('api/tests/reorder', dto);
  },

  async getTestEquipments(id: number): Promise<TestEquipmentDto[]> {
    const response = await apiClient.get<TestEquipmentDto[]>(`api/tests/${id}/equipments`);
    return response.data;
  },

  async updateTestEquipments(id: number, dto: UpdateTestEquipmentsDto): Promise<void> {
    await apiClient.put(`api/tests/${id}/equipments`, dto);
  },

  async getTestReagents(id: number): Promise<TestReagentDto[]> {
    const response = await apiClient.get<TestReagentDto[]>(`api/tests/${id}/reagents`);
    return response.data;
  },

  async updateTestReagents(id: number, dto: UpdateTestReagentsDto): Promise<void> {
    await apiClient.put(`api/tests/${id}/reagents`, dto);
  },

  async getCertifiedReferenceTests(): Promise<TestDto[]> {
    const response = await apiClient.get<TestDto[]>('api/tests/certified_reference');
    return (response.data || []).map(adaptTestFromApi);
  },

  async getCertifiedReferenceValues(testId: number, requiredIdx?: number[]): Promise<CrmValueItemDto[]> {
    const query = requiredIdx && requiredIdx.length > 0
      ? `?requiredIdx=${encodeURIComponent(requiredIdx.join(','))}`
      : '';
    const response = await apiClient.get<CrmValueItemDto[]>(`api/tests/${testId}/certified_reference_values${query}`);
    return response.data;
  },

  async validateUniqueness(property: string, value: string, id?: number | null, entity: string = "Test", scopeId?: number): Promise<boolean> {
    let url = `api/validate/unique?entity=${entity}&property=${property}&value=${encodeURIComponent(value)}`;
    if (id !== undefined && id !== null) {
      url += `&id=${id}`;
    }
    if (scopeId !== undefined) {
      url += `&scope_id=${scopeId}`;
    }
    const response = await apiClient.get<{ is_unique: boolean }>(url);
    return response.data.is_unique;
  },
};

export default testsService;
